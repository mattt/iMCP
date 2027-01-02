import ArgumentParser
import Darwin
import Foundation
import MCP
import XCTest

/// Runs commands against ``StubApp`` over a socket.
@MainActor
final class OneShotCommandTests: XCTestCase {
    private var app: StubApp!

    override func tearDown() async throws {
        app?.stop()
        app = nil
    }

    private nonisolated static func text(_ text: String, isError: Bool = false) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: isError)
    }

    // MARK: - Status

    func testStatusReportsServicesFromTheToolList() async throws {
        app = try StubApp(tools: ["utilities_beep", "weather_current", "weather_daily"])
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())

        let outcome = await runner.run("status", "--json")
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        let report = try JSONDecoder().decode(StatusCommand.Report.self, from: outcome.output)
        XCTAssertEqual(report.app, .init(running: true, version: "9.9.9"))
        XCTAssertEqual(report.client, .init(approved: true, name: "Command Line"))
        XCTAssertEqual(
            report.services.first { $0.id == "weather" },
            .init(id: "weather", name: "Weather", enabled: true, tools: ["weather_current", "weather_daily"])
        )
        XCTAssertEqual(report.services.first { $0.id == "location" }?.enabled, false)

        let text = await runner.run("status").text
        XCTAssertTrue(text.contains("iMCP: running (9.9.9)"), text)
        // The names are padded to the longest one, whichever services there are.
        XCTAssertNotNil(text.range(of: "\nWeather {2,}2 tools\n?", options: .regularExpression), text)
        XCTAssertNotNil(text.range(of: "\nLocation {2,}off\n", options: .regularExpression), text)
    }

    func testStatusWhenTheAppIsNotRunning() async throws {
        let outcome = await CommandRunner().run("status", "--json")
        XCTAssertEqual(outcome.exitCode, 3)
        XCTAssertEqual(
            outcome.text,
            #"{"app":{"running":false,"version":null},"client":{"approved":false,"name":null},"services":[]}"# + "\n"
        )
        XCTAssertTrue(outcome.errors.contains("Open iMCP"))
    }

    func testStatusWithoutApproval() async throws {
        app = try StubApp()
        let outcome = await CommandRunner(app: app).run("status")
        XCTAssertEqual(outcome.exitCode, 4)
        XCTAssertEqual(outcome.text, "iMCP: running\nClient: not approved\n")
        XCTAssertTrue(outcome.errors.contains("imcp auth login"))
    }

    // MARK: - Exit codes for connections

    func testConnectionFailuresMapToTheirExitCodes() {
        let closedDuringCheck = LocalSocket.Error.posix(call: "getsockopt", code: ECONNRESET)
        XCTAssertEqual(CommandFailure(connecting: closedDuringCheck), .notRunning)
        XCTAssertEqual(
            CommandFailure(connecting: LocalSocket.Error.posix(call: "connect", code: ENOENT)).code,
            .unavailable
        )
        let untrusted = CodeRequirement.UntrustedPeer(
            path: "/tmp/s",
            underlying: CodeRequirement.Error.rejected(-67050)
        )
        let failure = CommandFailure(connecting: untrusted)
        XCTAssertEqual(failure.code, .unavailable)
        XCTAssertTrue(failure.message.contains("isn't a signed copy of iMCP"))
    }

    /// An update that replaces or moves the open app leaves its process without the files that the check reads.
    func testAppThatChangedOnDiskSinceItOpenedHasItsOwnMessage() {
        let changed: OSStatus = -67034
        let missingFile: OSStatus = 100_002
        for error in [
            CodeRequirement.Error.rejected(changed), .rejected(missingFile), .noSuchCode(changed),
            .noSuchCode(missingFile),
        ] {
            let peer = CodeRequirement.UntrustedPeer(path: "/tmp/s", underlying: error)
            let failure = CommandFailure(connecting: peer)
            XCTAssertEqual(failure.code, .unavailable, "\(error)")
            XCTAssertTrue(failure.message.contains("Quit iMCP and open it again"), failure.message)
        }
        let invalid = CodeRequirement.UntrustedPeer(
            path: "/tmp/s",
            underlying: CodeRequirement.Error.invalidRequirement(missingFile)
        )
        XCTAssertNotEqual(CommandFailure(connecting: invalid), .replacedApp)
    }

    func testAppThatClosesBeforeItAnswersIsUnavailable() async {
        var runner = CommandRunner()
        runner.connect = {
            var descriptors: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw POSIXError(.EIO) }
            var on: Int32 = 1
            setsockopt(descriptors[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            close(descriptors[1])
            return descriptors[0]
        }
        let call = await runner.run("utilities", "beep")
        XCTAssertEqual(call.exitCode, 3)
        let login = await runner.run("auth", "login")
        XCTAssertEqual(login.exitCode, 3)
    }

    /// An app that was open during an update can't show a dialog for a command or keep it waiting.
    func testAppFromBeforeCommandsRefusesThemAtOnce() async throws {
        app = try StubApp()
        app.isFromBeforeCommands = true
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let start = ContinuousClock.now
        for command in ["beep", "login", "logout"] {
            let outcome = await runner.run(command == "beep" ? "utilities" : "auth", command)
            XCTAssertEqual(outcome.exitCode, 3, command)
            XCTAssertTrue(outcome.errors.contains("quit it and open it again"), outcome.errors)
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertEqual(app.hellos.map(\.version), [2, 2, 2])
        XCTAssertTrue(app.dialogs.isEmpty)
        XCTAssertNotNil(runner.credentials.credential, "A failed logout keeps the credential")
    }

    func testUnknownCredentialIsNotApproved() async throws {
        app = try StubApp()
        var runner = CommandRunner(app: app, credential: ClientCredential.generate())
        let stored = await runner.run("utilities", "beep")
        XCTAssertEqual(stored.exitCode, 4)
        XCTAssertTrue(app.calls.isEmpty)

        runner.variables = ["IMCP_CLIENT_CREDENTIAL": ClientCredential.generate()]
        let environment = await runner.run("utilities", "beep")
        XCTAssertEqual(environment.exitCode, 4)
        XCTAssertTrue(environment.errors.contains("IMCP_CLIENT_CREDENTIAL"))
    }

    func testEnvironmentCredentialTakesThePlaceOfTheStoredOne() async throws {
        app = try StubApp { _ in Self.text("true") }
        var runner = CommandRunner(app: app, credential: "imcp_stored")
        let credential = try app.trustedCredential()
        runner.variables = ["IMCP_CLIENT_CREDENTIAL": credential]
        let outcome = await runner.run("utilities", "beep")
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(app.hellos, [LocalSocketHello(credential: credential, prompt: false)])
        let login = await runner.run("auth", "login")
        XCTAssertEqual(login.exitCode, 1)
        XCTAssertEqual(app.hellos.count, 1)
    }

    // MARK: - Login and logout

    func testLoginStoresACredentialThatLaterCommandsUse() async throws {
        app = try StubApp { _ in Self.text("true") }
        app.loginOutcome = .approved(credential: "")
        let runner = CommandRunner(app: app)

        let login = await runner.run("auth", "login")
        XCTAssertEqual(login.exitCode, 0, login.errors)
        let credential = try XCTUnwrap(runner.credentials.credential)
        XCTAssertFalse((login.text + login.errors).contains(credential))
        XCTAssertEqual(app.hellos.last, LocalSocketHello(login: true, showsCode: true))

        let beep = await runner.run("utilities", "beep", "--sound", "Glass")
        XCTAssertEqual(beep.exitCode, 0, beep.errors)
        XCTAssertEqual(app.calls.map(\.name), ["utilities_beep"])
        XCTAssertEqual(app.calls.first?.arguments, ["sound": "Glass"])
        XCTAssertEqual(app.hellos.last, LocalSocketHello(credential: credential, prompt: false))

        let status = await runner.run("auth", "status", "--json")
        XCTAssertEqual(status.text, #"{"approved":true,"credentialSource":"keychain"}"# + "\n")

        // The app removes the first login after the second one is saved.
        _ = await runner.run("auth", "login")
        XCTAssertNotEqual(runner.credentials.credential, credential)
        XCTAssertFalse(app.trusts(credential))
        XCTAssertTrue(app.trusts(runner.credentials.credential))

        let second = runner.credentials.credential
        let logout = await runner.run("auth", "logout")
        XCTAssertEqual(logout.exitCode, 0, logout.errors)
        XCTAssertNil(runner.credentials.credential)
        XCTAssertFalse(app.trusts(second))
        let denied = await runner.run("auth", "status", "--json")
        XCTAssertEqual(denied.exitCode, 4)
        XCTAssertEqual(denied.text, #"{"approved":false,"credentialSource":null}"# + "\n")
    }

    func testTheTerminalAndTheDialogShowTheSameCode() async throws {
        app = try StubApp()
        app.loginOutcome = .approved(credential: "")
        var shown: [String] = []
        for isTerminal in [true, false, false] {
            var runner = CommandRunner(app: app)
            runner.isOutputTerminal = isTerminal
            let login = await runner.run("auth", "login")
            XCTAssertEqual(login.exitCode, 0, login.errors)
            let code = try XCTUnwrap(app.dialogs.last?.loginCode)
            XCTAssertTrue(login.errors.hasPrefix("Login code: \(code.text)\n"), login.errors)
            XCTAssertTrue(login.output.isEmpty, "The code is a message, not a result")
            shown.append(code.text)
        }
        XCTAssertEqual(app.dialogs.count, 3)
        XCTAssertGreaterThan(Set(shown).count, 1, "Each login has its own code")
        let json = await CommandRunner(app: app).run("auth", "login", "--json")
        XCTAssertEqual(json.exitCode, 64)
        XCTAssertEqual(app.dialogs.count, 3)
    }

    /// Neither a credential without a code nor a line that isn't a code gets a person to compare anything.
    func testLoginFailsWithAnAppThatSendsNoCode() async throws {
        app = try StubApp()
        app.loginOutcome = .approved(credential: "")
        let runner = CommandRunner(app: app, credential: "imcp_old")
        for reply in [
            LocalSocketReply(credential: "imcp_new"), LocalSocketReply(), LocalSocketReply(code: "\u{1B}[2J12"),
        ] {
            app.loginProtocol = .first(reply)
            let login = await runner.run("auth", "login")
            XCTAssertEqual(login.exitCode, 3)
            XCTAssertTrue(login.errors.contains("quit it and open it again"), login.errors)
            XCTAssertFalse(login.errors.contains("Login code:"), login.errors)
            XCTAssertEqual(runner.credentials.credential, "imcp_old")
        }
    }

    func testLoginStopsWaitingForAnAppThatDoesNotKnowIt() async throws {
        app = try StubApp()
        app.loginProtocol = .silent
        let path = app.path
        nonisolated(unsafe) var environment = CommandEnvironment.system
        environment.connect = { try LocalSocket.connect(to: path) }
        environment.credentials = FakeCredentialStore()
        let failure = await Task.detached { () -> CommandFailure? in
            do {
                _ = try ToolSession.login(
                    environment: environment,
                    timeout: .seconds(5),
                    codeTimeout: .milliseconds(200),
                    showCode: { _ in XCTFail("There is no code") },
                    save: { _ in XCTFail("There is no credential") }
                )
                return nil
            } catch {
                return error as? CommandFailure
            }
        }.value
        XCTAssertEqual(failure?.code, .unavailable)
        XCTAssertEqual(failure?.message.contains("quit it and open it again"), true)
    }

    /// A command from before the code sends a login without `showsCode`, and reads the answer as it did then.
    func testAppRefusesALoginThatCannotShowTheCode() async throws {
        app = try StubApp()
        app.loginOutcome = .approved(credential: "")
        let path = app.path
        let environment = { () -> CommandEnvironment in
            var environment = CommandEnvironment.system
            environment.connect = { try LocalSocket.connect(to: path) }
            environment.credentials = FakeCredentialStore()
            return environment
        }()
        XCTAssertThrowsError(
            try ToolSession.exchange(
                LocalSocketHello(login: true),
                environment: environment,
                timeout: .seconds(5)
            )
        ) {
            XCTAssertEqual(($0 as? CommandFailure)?.code, .unavailable)
            XCTAssertEqual(($0 as? CommandFailure)?.message.contains("up to date"), true)
        }
        XCTAssertTrue(app.dialogs.isEmpty)
        XCTAssertEqual(app.trustedCount, 0)
    }

    func testDeniedAndExpiredLogins() async throws {
        app = try StubApp()
        let runner = CommandRunner(app: app, credential: "imcp_old")
        app.loginOutcome = .denied
        let denied = await runner.run("auth", "login")
        XCTAssertEqual(denied.exitCode, 2)
        app.loginOutcome = .expired
        let expired = await runner.run("auth", "login")
        XCTAssertEqual(expired.exitCode, 1)
        XCTAssertTrue(expired.errors.contains("Wait 30 seconds"), expired.errors)
        XCTAssertEqual(runner.credentials.credential, "imcp_old")
    }

    func testLoginThatTheKeychainRefusesLeavesNoTrustedClient() async throws {
        app = try StubApp()
        app.loginOutcome = .approved(credential: "")
        let earlier = try app.trustedCredential()
        let runner = CommandRunner(app: app, credential: earlier)
        runner.credentials.failsToSave = true
        let outcome = await runner.run("auth", "login")
        XCTAssertEqual(outcome.exitCode, 1)
        // The app hears of the failure when the connection closes. The earlier login still works.
        for _ in 0 ..< 200 where app.trustedCount != 1 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(app.trustedCount, 1)
        XCTAssertTrue(app.trusts(earlier))
        XCTAssertEqual(runner.credentials.credential, earlier)
    }

    func testRefusedLogins() async throws {
        app = try StubApp()
        let runner = CommandRunner(app: app)
        app.loginOutcome = .busy
        let busy = await runner.run("auth", "login")
        XCTAssertEqual(busy.exitCode, 1)
        // Another program can have the open login, so its dialog must not look like this one's.
        XCTAssertFalse(busy.errors.contains("Login code:"), busy.errors)
        XCTAssertTrue(busy.errors.contains("a login that you didn't start, don't allow it"), busy.errors)
        app.loginOutcome = .disabled
        let disabled = await runner.run("auth", "login")
        XCTAssertEqual(disabled.exitCode, 3)
    }

    func testSavingReplacesTheKeychainItemAndNeverUpdatesIt() throws {
        var steps: [String] = []
        var store = KeychainCredentialStore()
        store.copy = { _, _ in errSecItemNotFound }
        store.remove = { _ in
            steps.append("delete"); return errSecSuccess
        }
        store.add = { item in
            steps.append("add")
            XCTAssertNil((item as NSDictionary)[kSecAttrAccess])
            return errSecSuccess
        }
        try store.save("imcp_x")
        XCTAssertEqual(steps, ["delete", "add"])

        store.remove = { _ in errSecAuthFailed }
        XCTAssertThrowsError(try store.save("imcp_x"))
        XCTAssertEqual(steps, ["delete", "add"], "Another program's item is never written to")
        store.remove = { _ in errSecSuccess }
        store.add = { _ in errSecDuplicateItem }
        XCTAssertThrowsError(try store.save("imcp_x"))
    }

    func testLogoutKeepsTheCredentialWhenTheAppIsNotRunning() async {
        let runner = CommandRunner(credential: "imcp_x")
        let outcome = await runner.run("auth", "logout")
        XCTAssertEqual(outcome.exitCode, 3)
        XCTAssertEqual(runner.credentials.credential, "imcp_x")
    }

    // MARK: - Results

    func testJSONIsTheToolsResultUnchanged() async throws {
        let json = #"{"@type":"GeoCoordinates","latitude":45.50,"longitude":-122.6,"note":"a\u001bb"}"#
        app = try StubApp { _ in Self.text(json) }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let raw = await runner.run("location", "current", "--json")
        XCTAssertEqual(raw.text, json + "\n")
        let text = await runner.run("location", "current")
        XCTAssertEqual(text.text, "latitude: 45.50\nlongitude: -122.6\nnote: ab\n")
    }

    func testToolErrorIsAFailureWithTheToolsMessage() async throws {
        app = try StubApp { _ in Self.text("No location found for address", isError: true) }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let outcome = await runner.run("location", "geocode", "Nowhere")
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(outcome.text, "")
        XCTAssertEqual(outcome.errors, "imcp: No location found for address\n")
    }

    func testRemindersToolThatIsOffGetsAReason() throws {
        let off = RemindersInputError(code: "tool_disabled", message: "Off")
        XCTAssertEqual(try CallTool.Result(toolError: off).refusal, .toolDisabled)
        XCTAssertNil(try CallTool.Result(toolError: RemindersInputError(code: "invalid_due", message: "x")).refusal)
    }

    func testRefusalsMapToTheirExitCodes() async throws {
        // The tool's name says which refusal the app gives.
        app = try StubApp { parameters in
            guard let refusal = ToolRefusal(rawValue: parameters.name) else {
                return Self.text("Failed", isError: true)
            }
            return CallTool.Result(refusal: refusal, text: "Refused")
        }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let expected: [ToolRefusal: Int32] = [
            .serviceOff: 5, .toolDisabled: 5, .writesDisabled: 5, .disabled: 3, .notFound: 1,
        ]
        for refusal in ToolRefusal.allCases {
            let outcome = await runner.run("api", refusal.rawValue)
            XCTAssertEqual(outcome.exitCode, expected[refusal], refusal.rawValue)
            XCTAssertEqual(outcome.errors, "imcp: Refused\n")
        }
        let failed = await runner.run("api", "other")
        XCTAssertEqual(failed.exitCode, 1)
    }

    func testWritesDisabledErrorKeepsItsTextAndGetsAReason() throws {
        let error = WritesDisabledError(tool: "events_create")
        let result = try CallTool.Result(toolError: error)
        XCTAssertEqual(result.refusal, .writesDisabled)
        XCTAssertEqual(result.isError, true)
        guard case .text(let text, _, _) = result.content.first else { return XCTFail("No text") }
        XCTAssertEqual(text, "Error: \(error.description)")
        let encoded = try JSONEncoder().encode(result)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["_meta"] as? [String: String], ["imcp/reason": "writesDisabled"])
        XCTAssertNil(try CallTool.Result(toolError: POSIXError(.EIO)).refusal)
    }

    func testInputThatCannotBeReadIsAFailureWithAMessage() async {
        let outcome = await CommandRunner().run("api", "t", "--input", "/nonexistent/input.json")
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertTrue(outcome.errors.hasPrefix("imcp: Couldn't read /nonexistent/input.json"), outcome.errors)
    }

    /// A command whose input fails while it builds its call, as a service command with `--input` can.
    private struct Unreadable: ToolCommand {
        static let uses = [ToolUse("t")]
        @OptionGroup var output: OutputOptions
        func call() throws -> ToolCall { throw CommandFailure(code: .cancelled, message: "No input") }
    }

    func testFailureWhileBuildingACallKeepsItsCode() {
        XCTAssertThrowsError(try Unreadable.parse([]).run()) {
            XCTAssertEqual($0 as? ExitCode, ExitCode(2))
        }
    }

    func testSoundThatDoesNotPlayIsAFailure() async throws {
        app = try StubApp { _ in Self.text("false") }
        let outcome = await CommandRunner(app: app, credential: try app.trustedCredential()).run("utilities", "beep")
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(outcome.text, "")
    }

    func testNumbersThatJSONCannotHoldAreUsageErrors() async {
        for value in ["nan", "inf"] {
            let outcome = await CommandRunner().run("weather", "current", "--latitude", value, "--longitude", "0")
            XCTAssertEqual(outcome.exitCode, 64, outcome.errors)
        }
    }

    /// The runner has no app, so a command that connects before it checks the number exits with 3.
    func testNumbersThatJSONCannotHoldAreUsageErrorsInEveryKindOfCommand() async throws {
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: photo)
        defer { try? FileManager.default.removeItem(at: photo) }
        let runner = CommandRunner(credential: "imcp_x")
        let outcomes = [
            await runner.run("maps", "explore", "cafe", "--latitude", "nan", "--longitude", "0"),
            // These two are noted commands.
            await runner.run("files", "search", "--name", "x", "--time-budget-seconds", "nan"),
            await runner.run("photos", "list", "--latitude", "nan", "--longitude", "0", "--radius", "5"),
            // The tool takes the place as an object.
            await runner.run("photos", "save", "--input", photo.path, "--latitude", "nan", "--longitude", "0"),
        ]
        for outcome in outcomes {
            XCTAssertEqual(outcome.exitCode, 64, outcome.errors)
            XCTAssertTrue(outcome.errors.contains("isn't a finite number"), outcome.errors)
        }
    }

    func testNestedNumbersAreChecked() {
        let numbers: [Value] = [
            .double(.nan), .array([1, .double(.infinity)]), .object(["a": .array([.double(.nan)])]),
        ]
        for number in numbers {
            XCTAssertThrowsError(try ToolCall(tool: "t", arguments: ["x": number]).validate()) {
                XCTAssertTrue("\($0)".contains("x"), "\($0)")
            }
        }
        let call = ToolCall(tool: "t", arguments: ["x": .object(["a": [1, 2.5, "nan", true, nil]])])
        XCTAssertNoThrow(try call.validate())
    }

    func testCommandsWithoutJSONDoNotListItInTheirHelp() async {
        let commands: [(type: ParsableCommand.Type, arguments: [String])] = [
            (CaptureCommand.Photo.self, ["capture", "photo"]),
            (CaptureCommand.Audio.self, ["capture", "audio"]),
            (CaptureCommand.Screenshot.self, ["capture", "screenshot"]),
            (VoiceMemosCommand.Audio.self, ["voice-memos", "audio", "x"]),
            (VoicemailCommand.Audio.self, ["voicemail", "audio", "x"]),
            (
                MapsCommand.Image.self,
                [
                    "maps", "image", "--latitude", "0", "--longitude", "0", "--latitude-delta", "1",
                    "--longitude-delta", "1",
                ]
            ),
            (PhotosCommand.Image.self, ["photos", "image", "x"]),
            (PhotosCommand.ContactSheet.self, ["photos", "contact-sheet", "x"]),
        ]
        for command in commands {
            let help = Root.helpMessage(for: command.type)
            XCTAssertFalse(help.contains("--json"), help)
            XCTAssertTrue(help.contains("--output"), help)
            XCTAssertThrowsError(try Root.parseAsRoot(command.arguments + ["--json"])) {
                XCTAssertTrue(Root.message(for: $0).contains("has no --json"), Root.message(for: $0))
            }
        }
        XCTAssertTrue(Root.helpMessage(for: MessagesCommand.Attachment.self).contains("--json"))
    }

    func testLargeFileInAnArgumentFitsTheMessageLimit() async throws {
        app = try StubApp { _ in Self.text("true") }
        // Base64 of these bytes is all slashes: 9.3 MB, or 18.7 MB if each one is escaped.
        let base64 = Data(repeating: 0xFF, count: 7_000_000).base64EncodedString()
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())
        runner.input = Data("{\"data\":\"\(base64)\"}".utf8)
        let outcome = await runner.run("api", "t", "--input", "-")
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(app.calls.first?.arguments?["data"]?.stringValue?.count, base64.count)
    }

    func testTextResultGoesToTheOutputPath() async throws {
        app = try StubApp { _ in Self.text("[1]") }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("target.json")
        let link = folder.appendingPathComponent("link.json")
        try Data("old".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let outcome = await runner.run("api", "t", "-o", link.path)
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(outcome.text, "")
        XCTAssertEqual(try Data(contentsOf: target), Data("[1]\n".utf8))
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))

        let device = await runner.run("api", "t", "-o", "/dev/null")
        XCTAssertEqual(device.exitCode, 0, device.errors)
        let calls = app.calls.count
        for path in [folder.path, folder.path + "/missing/a.json"] {
            let refused = await runner.run("api", "t", "-o", path)
            XCTAssertEqual(refused.exitCode, 1)
        }
        XCTAssertEqual(app.calls.count, calls, "The tool must not run when its result has nowhere to go")
    }

    func testReferencedFileIsCopiedBeforeTheSessionCloses() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)/Library/Caches/Photos/x")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("a.jpg")
        try Data("image".utf8).write(to: source)
        let copy = folder.appendingPathComponent("copy.jpg")
        let json = #"{"@type":"ImageObject","contentUrl":"\#(source.absoluteString)"}"#
        app = try StubApp { _ in Self.text(json) }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())

        let kept = await runner.run("api", "photo_image_fetch", "-o", copy.path)
        XCTAssertEqual(kept.exitCode, 0, kept.errors)
        XCTAssertEqual(try Data(contentsOf: copy), Data("image".utf8))
        let lost = await runner.run("api", "photo_image_fetch")
        XCTAssertEqual(lost.exitCode, 1)
        XCTAssertTrue(lost.errors.contains("Use -o"), lost.errors)
        let noted = await runner.run("photos", "list")
        XCTAssertEqual(noted.exitCode, 1)
        XCTAssertTrue(noted.output.isEmpty, noted.text)
    }

    func testContactPhotoCopiesTheReferenceToAFileOrStandardOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Library/Caches/Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = folder.appendingPathComponent("a.png")
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        try bytes.write(to: source)
        let destination = root.appendingPathComponent("copy.png")
        let json = #"{"@type":"ImageObject","contentUrl":"\#(source.absoluteString)"}"#
        app = try StubApp { _ in Self.text(json) }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())

        let saved = await runner.run("contacts", "photo", "c1", "-o", destination.path)
        XCTAssertEqual(saved.exitCode, 0, saved.errors)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)

        let redirected = await runner.run("contacts", "photo", "c1")
        XCTAssertEqual(redirected.exitCode, 0, redirected.errors)
        XCTAssertEqual(redirected.output, bytes)
    }

    func testAPICallsAnyToolWithFieldsAndInput() async throws {
        app = try StubApp { _ in Self.text("[1]") }
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())
        runner.input = Data(#"{"a":[1,2],"b":"old"}"#.utf8)
        let outcome = await runner.run(
            "api",
            "some_tool",
            "--input",
            "-",
            "-F",
            "b=new=er",
            "-F",
            "n=-1.5",
            "-F",
            "i=3",
            "-F",
            "t=true"
        )
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(outcome.text, "[1]\n")
        XCTAssertEqual(app.calls.first?.name, "some_tool")
        XCTAssertEqual(
            app.calls.first?.arguments,
            ["a": [1, 2], "b": "new=er", "n": .double(-1.5), "i": 3, "t": true]
        )
        let badField = await runner.run("api", "some_tool", "-F", "novalue")
        XCTAssertEqual(badField.exitCode, 64)
        runner.input = Data("[]".utf8)
        let badInput = await runner.run("api", "some_tool", "--input", "-")
        XCTAssertEqual(badInput.exitCode, 64)
    }

    func testFilesAreWrittenToAPathOrAPipeAndNeverToATerminal() async throws {
        // The image is large, so that it arrives in many pieces.
        let image = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        app = try StubApp { _ in
            CallTool.Result(
                content: [
                    .image(data: image.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil)
                ],
                isError: false
            )
        }
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let file = await runner.run("api", "image", "-o", url.path)
        XCTAssertEqual(file.exitCode, 0, file.errors)
        XCTAssertEqual(try Data(contentsOf: url), image)
        XCTAssertTrue(file.output.isEmpty)

        let pipe = await runner.run("api", "image", "--output", "-")
        XCTAssertEqual(pipe.output, image)

        runner.isOutputTerminal = true
        let terminal = await runner.run("api", "image")
        XCTAssertEqual(terminal.exitCode, 1)
        XCTAssertTrue(terminal.output.isEmpty)
    }

    /// Checks the query alone. No test reads or writes the login Keychain.
    func testKeychainQueryNamesTheFileBasedItem() {
        XCTAssertEqual(KeychainCredentialStore.service, "co.dododo.iMCP.command-line")
        XCTAssertNil(KeychainCredentialStore.query[kSecUseDataProtectionKeychain])
    }
}
