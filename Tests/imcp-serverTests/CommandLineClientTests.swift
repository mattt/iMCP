import Darwin
import Foundation
import MCP
import XCTest

/// Tests for the hello fields of one-shot commands
/// and for what the app decides about the command-line client.
///
/// These tests use in-memory storage, so they don't touch the Keychain.
@MainActor
final class CommandLineClientTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var storage: InMemoryClientRecordStorage!

    override func setUp() async throws {
        suiteName = "imcp-command-line-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        storage = InMemoryClientRecordStorage()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeStore() -> ClientCredentialStore {
        ClientCredentialStore(storage: storage, defaults: defaults, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    // MARK: - Hello

    func testNewFieldsRoundTrip() throws {
        let login = LocalSocketHello(credential: "imcp_old", login: true, showsCode: true)
        XCTAssertEqual(
            String(decoding: try login.encoded(), as: UTF8.self),
            #"{"credential":"imcp_old","login":true,"showsCode":true,"version":2}"# + "\n"
        )
        XCTAssertEqual(try LocalSocketHello.decode(try login.encoded().dropLast()), login)

        let command = LocalSocketHello(credential: "imcp_x", prompt: false)
        XCTAssertEqual(
            String(decoding: try command.encoded(), as: UTF8.self),
            #"{"credential":"imcp_x","prompt":false,"version":2}"# + "\n"
        )
        XCTAssertEqual(try LocalSocketHello.decode(try command.encoded().dropLast()), command)

        let logout = LocalSocketHello(credential: "imcp_x", logout: true)
        XCTAssertEqual(try LocalSocketHello.decode(try logout.encoded().dropLast()), logout)
    }

    func testHelloWithoutNewFieldsIsAnMCPSessionThatCanPrompt() throws {
        let hello = try LocalSocketHello.decode(Data(#"{"version":1,"credential":"imcp_x"}"#.utf8))
        XCTAssertNil(hello.login)
        XCTAssertNil(hello.showsCode)
        XCTAssertNil(hello.prompt)
        XCTAssertNil(hello.logout)
        XCTAssertEqual(hello.purpose, .session(prompts: true))
        // The proxy's hello has no new keys.
        XCTAssertEqual(
            String(decoding: try LocalSocketHello(credential: "imcp_x").encoded(), as: UTF8.self),
            #"{"credential":"imcp_x","version":1}"# + "\n"
        )
    }

    func testPurpose() {
        XCTAssertEqual(LocalSocketHello(prompt: false).purpose, .session(prompts: false))
        XCTAssertEqual(LocalSocketHello(prompt: true).purpose, .session(prompts: true))
        XCTAssertEqual(LocalSocketHello(login: true, showsCode: true).purpose, .login(showsCode: true))
        // A command from before the code asks for a login that the app refuses.
        XCTAssertEqual(LocalSocketHello(login: true).purpose, .login(showsCode: false))
        XCTAssertEqual(LocalSocketHello(login: true, showsCode: false).purpose, .login(showsCode: false))
        XCTAssertEqual(LocalSocketHello(showsCode: true).purpose, .session(prompts: true))
        XCTAssertEqual(LocalSocketHello(login: false, logout: false).purpose, .session(prompts: true))
        XCTAssertEqual(LocalSocketHello(logout: true).purpose, .logout)
        XCTAssertEqual(LocalSocketHello(login: true, prompt: false).purpose, .login(showsCode: false))
        XCTAssertNil(LocalSocketHello(login: true, logout: true).purpose)
    }

    func testFieldsOfTheWrongTypeFailTheHello() {
        XCTAssertThrowsError(try LocalSocketHello.decode(Data(#"{"version":1,"prompt":"no"}"#.utf8)))
        XCTAssertThrowsError(try LocalSocketHello.decode(Data(#"{"version":1,"login":1}"#.utf8)))
        XCTAssertThrowsError(try LocalSocketHello.decode(Data(#"{"version":1,"login":true,"showsCode":"yes"}"#.utf8)))
    }

    /// iMCP 1.10.0 and earlier accept only version 1, so they take `imcp-server` and refuse a command.
    func testEachKindOfSessionSendsItsVersion() throws {
        let server = LocalSocketHello.fromEnvironment([LocalSocketHello.credentialEnvironmentVariable: "imcp_x"])
        XCTAssertEqual(server.credential, "imcp_x")
        XCTAssertEqual(server.version, 1)
        XCTAssertEqual(LocalSocketHello.fromEnvironment([:], unidentifiedReason: "reason").version, 1)

        XCTAssertEqual(LocalSocketHello(credential: "imcp_x", prompt: false).version, 2)
        XCTAssertEqual(LocalSocketHello(login: true, showsCode: true).version, 2)
        XCTAssertEqual(LocalSocketHello(credential: "imcp_x", logout: true).version, 2)
    }

    func testReplyRoundTrips() throws {
        let reply = LocalSocketReply(credential: "imcp_new")
        XCTAssertEqual(String(decoding: try reply.encoded(), as: UTF8.self), #"{"credential":"imcp_new"}"# + "\n")
        XCTAssertEqual(try LocalSocketReply.decode(try reply.encoded().dropLast()), reply)
        XCTAssertEqual(
            String(decoding: try CommandLineClient.LoginOutcome.denied.reply.encoded(), as: UTF8.self),
            #"{"error":"denied"}"# + "\n"
        )
        XCTAssertEqual(
            String(decoding: try CommandLineClient.LoginOutcome.expired.reply.encoded(), as: UTF8.self),
            #"{"error":"expired"}"# + "\n"
        )
        XCTAssertEqual(CommandLineClient.LoginOutcome.failed.reply.error, "failed")
        XCTAssertEqual(CommandLineClient.LoginOutcome.approved(credential: "imcp_a").reply.credential, "imcp_a")
    }

    func testReplyReportsThatThePeerIsGone() throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        defer { close(descriptors[0]) }
        var on: Int32 = 1
        setsockopt(descriptors[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        let reply = LocalSocketReply(credential: "imcp_new")
        XCTAssertTrue(reply.write(to: descriptors[0]))
        XCTAssertEqual(
            try LocalSocketReply.decode(
                LocalSocket.readLine(from: descriptors[1], maximumLength: 1024, timeout: .seconds(2))
            ),
            reply
        )
        close(descriptors[1])
        XCTAssertFalse(reply.write(to: descriptors[0]))
    }

    // MARK: - Connections that can't prompt

    func testNoCredentialIsDeniedWithoutPrompt() {
        XCTAssertNil(makeStore().recordWithoutPrompt(credential: nil))
    }

    func testUnknownCredentialIsDeniedWithoutPrompt() {
        let store = makeStore()
        XCTAssertNil(store.recordWithoutPrompt(credential: ClientCredential.generate()))
        XCTAssertNil(store.recordWithoutPrompt(credential: "not a credential"))
    }

    func testUntrustedCredentialIsDeniedWithoutPrompt() throws {
        let store = makeStore()
        let (credential, _) = try store.issue(name: "Client", trusted: false)
        XCTAssertNil(store.recordWithoutPrompt(credential: credential))
    }

    func testTrustedCredentialIsApprovedWithoutPrompt() throws {
        let store = makeStore()
        let (credential, record) = try store.issue(name: "Client", trusted: true)
        XCTAssertEqual(store.recordWithoutPrompt(credential: credential), record)
    }

    func testTrustedSignatureAloneIsDeniedWithoutPrompt() throws {
        let store = makeStore()
        _ = try store.trust(ClientSignature(identifier: "com.example.client", team: "ABCDE12345"), name: "Client")
        XCTAssertNil(store.recordWithoutPrompt(credential: nil))
    }

    // MARK: - Login and logout

    func testLoginRequestNamesTheCommandLineAndSharesNoDialog() {
        let code = LoginCode.generate()
        let request = makeStore().loginRequest(code: code)
        XCTAssertTrue(request.isLogin)
        XCTAssertEqual(request.loginCode, code)
        XCTAssertEqual(request.claimedName, "Command Line")
        XCTAssertEqual(request.title, "Allow “Command Line” to connect to iMCP?")
        XCTAssertNil(request.alwaysAllowNote)
        XCTAssertNotNil(request.cooldownKey)
        XCTAssertEqual(
            request.identityNote,
            "iMCP can’t tell which program asked. "
                + "Allow this only if you just ran “imcp auth login” and your terminal shows the same code."
        )
        XCTAssertEqual(request.sharedAccessNote, "Other apps and scripts that run imcp get the same access.")
        let (first, second) = (UUID(), UUID())
        XCTAssertNotEqual(request.approvalKey(connectionID: first), request.approvalKey(connectionID: second))
    }

    func testLoginCodesAreSixDigitsAndDiffer() {
        let codes = (0 ..< 200).map { _ in LoginCode.generate() }
        for code in codes {
            XCTAssertEqual(LoginCode(code.digits), code)
        }
        // With a million codes, 200 random ones almost never share more than a few.
        XCTAssertGreaterThan(Set(codes.map(\.digits)).count, 190)
        XCTAssertEqual(Set(codes.flatMap(\.digits)).count, 10, "Every digit occurs")
    }

    func testLoginCodeText() throws {
        let code = try XCTUnwrap(LoginCode("048213"))
        XCTAssertEqual(code.text, "048 213")
        XCTAssertEqual(code.spokenText, "0 4 8, 2 1 3")
    }

    func testOnlySixDigitsAreALoginCode() {
        for text in ["", "12345", "1234567", "12345a", "123 45", "١٢٣٤٥٦", "12345\n", "\u{1B}[2J12"] {
            XCTAssertNil(LoginCode(text), text)
        }
    }

    func testAnotherClientCannotShowALoginCode() {
        let decision = makeStore().evaluate(credential: nil, claimedName: "Command Line\nLogin code\n048 213")
        guard case .ask(let request) = decision else { return XCTFail("An unknown client needs approval") }
        XCTAssertNil(request.loginCode)
        XCTAssertFalse(request.isLogin)
        XCTAssertFalse(request.title.contains("048"))
        XCTAssertEqual(
            request.identityNote,
            "iMCP can’t verify the app that calls itself “Command Line Login code 048 213”."
        )
    }

    func testApprovedLoginIssuesATrustedCredential() throws {
        let store = makeStore()
        let login = try store.login()

        XCTAssertNotNil(ClientCredential.identifier(for: login.credential))
        XCTAssertEqual(login.record.name, "Command Line")
        XCTAssertTrue(login.record.isTrusted)
        XCTAssertEqual(login.record.isCommandLine, true)
        XCTAssertEqual(store.recordWithoutPrompt(credential: login.credential), login.record)
        XCTAssertEqual(store.trustedRecords.map(\.name), ["Command Line"])
        // The mark survives a relaunch.
        XCTAssertEqual(makeStore().recordWithoutPrompt(credential: login.credential)?.isCommandLine, true)
    }

    func testAnotherClientWithTheNameIsNotTheCommandLine() throws {
        let (_, record) = try makeStore().issue(name: "Command Line", trusted: true)
        XCTAssertNil(record.isCommandLine)
        // A record from an earlier version has no mark.
        let old = #"{"id":"a","name":"Client","issuedAt":0,"isTrusted":true}"#
        XCTAssertNil(try JSONDecoder().decode(ClientRecord.self, from: Data(old.utf8)).isCommandLine)
    }

    func testCompletedLoginRemovesEveryEarlierLoginAndNoOtherClient() throws {
        let store = makeStore()
        var sessions = CredentialSessions()
        let (first, second) = (try store.login(), try store.login())
        let (other, _) = try store.issue(name: "Command Line", trusted: true)
        let connection = UUID()
        sessions.approve(connection, recordID: first.record.id)

        // The earlier logins work until `imcp` has saved the new credential.
        let new = try store.login()
        XCTAssertNotNil(store.recordWithoutPrompt(credential: first.credential))

        let result = try XCTUnwrap(store.completeLogin(credential: new.credential, sessions: &sessions))
        XCTAssertTrue(result.removedEarlier)
        XCTAssertNil(result.removal.error)
        XCTAssertEqual(result.removal.connections, [connection])
        XCTAssertNil(store.recordWithoutPrompt(credential: first.credential))
        XCTAssertNil(store.recordWithoutPrompt(credential: second.credential))
        XCTAssertNotNil(store.recordWithoutPrompt(credential: new.credential))
        XCTAssertNotNil(store.recordWithoutPrompt(credential: other))
        XCTAssertNil(store.completeLogin(credential: other, sessions: &sessions))
    }

    func testLogoutDoesNotRemoveAnotherClient() throws {
        let store = makeStore()
        var sessions = CredentialSessions()
        let (credential, _) = try store.issue(name: "Client", trusted: true)
        XCTAssertNil(store.logout(credential: credential, sessions: &sessions))
        XCTAssertNotNil(store.recordWithoutPrompt(credential: credential))
    }

    func testDeniedLoginMakesTheNextOneWait() {
        let request = makeStore().loginRequest(code: .generate())
        var queue = ApprovalQueue<ClientCredentialStore.Request, Int>()
        let start = ContinuousClock.now
        func enqueue(_ id: UUID, at now: ContinuousClock.Instant)
            -> ApprovalQueue<ClientCredentialStore.Request, Int>.Admission
        {
            queue.enqueue(
                key: request.approvalKey(connectionID: id),
                cooldownKey: request.cooldownKey,
                request: request,
                id: id,
                waiter: 0,
                now: now
            )
        }
        let first = UUID()
        _ = enqueue(first, at: start)
        _ = queue.resolve(key: request.approvalKey(connectionID: first), approved: false, now: start)
        XCTAssertEqual(enqueue(UUID(), at: start.advanced(by: .seconds(1))), .rejected(.coolingDown))
        guard case .show = enqueue(UUID(), at: start.advanced(by: .seconds(31))) else {
            return XCTFail("The wait ends")
        }
    }

    func testCredentialIsDeliveredOnlyWhenImcpSaysThatItSavedIt() throws {
        for (answer, expected) in [("{\"saved\":true}\n", true), ("{\"saved\":false}\n", false), ("", false)] {
            var descriptors: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
            defer { close(descriptors[0]) }
            XCTAssertEqual(write(descriptors[1], answer, answer.utf8.count), answer.utf8.count)
            shutdown(descriptors[1], SHUT_WR)
            XCTAssertEqual(
                CommandLineClient.deliver("imcp_x", to: descriptors[0], timeout: .seconds(2)),
                expected,
                answer
            )
            close(descriptors[1])
        }
    }

    func testCommandLineNotifiesAfterAPause() {
        var notifications = CommandLineClient.Notifications()
        let start = ContinuousClock.now
        XCTAssertTrue(notifications.connect(recordID: "a", now: start))
        XCTAssertFalse(notifications.connect(recordID: "a", now: start.advanced(by: .seconds(30))))
        // The pause counts from the last connection, not from the last notification.
        XCTAssertFalse(notifications.connect(recordID: "a", now: start.advanced(by: .seconds(10 * 60))))
        XCTAssertTrue(notifications.connect(recordID: "a", now: start.advanced(by: .seconds(20 * 60))))
        XCTAssertTrue(notifications.connect(recordID: "b", now: start.advanced(by: .seconds(20 * 60))))
    }

    func testPeerMonitorReportsThatImcpQuit() async throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let descriptor = descriptors[0]
        let closed = expectation(description: "closed")
        let monitor = SocketPeerMonitor(descriptor: descriptor) { closed.fulfill() }
        XCTAssertTrue(LocalSocket.isPeerWaiting(on: descriptor))

        close(descriptors[1])
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertFalse(LocalSocket.isPeerWaiting(on: descriptor))
        await monitor.stop()
        close(descriptor)
    }

    func testPeerMonitorStopsWithoutReporting() async throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let monitor = SocketPeerMonitor(descriptor: descriptors[0]) { XCTFail("The peer is still there") }
        await monitor.stop()
        close(descriptors[0])
        close(descriptors[1])
    }

    func testLogoutRevokesTheRecord() throws {
        let store = makeStore()
        var sessions = CredentialSessions()
        let login = try store.login()
        let connection = UUID()
        sessions.approve(connection, recordID: login.record.id)

        let removal = try XCTUnwrap(store.logout(credential: login.credential, sessions: &sessions))

        XCTAssertNil(removal.error)
        XCTAssertEqual(removal.connections, [connection])
        XCTAssertNil(store.recordWithoutPrompt(credential: login.credential))
        XCTAssertTrue(try storage.loadAll().isEmpty)
        XCTAssertEqual(CommandLineClient.logoutReply(revoked: true, error: nil), LocalSocketReply(revoked: true))
    }

    func testLogoutWithAnUnknownCredentialRemovesNothing() throws {
        let store = makeStore()
        var sessions = CredentialSessions()
        let login = try store.login()

        XCTAssertNil(store.logout(credential: nil, sessions: &sessions))
        XCTAssertNil(store.logout(credential: ClientCredential.generate(), sessions: &sessions))
        XCTAssertNotNil(store.recordWithoutPrompt(credential: login.credential))
        XCTAssertEqual(CommandLineClient.logoutReply(revoked: false, error: nil), LocalSocketReply(revoked: false))
        XCTAssertEqual(
            CommandLineClient.logoutReply(revoked: true, error: POSIXError(.EIO)),
            LocalSocketReply(error: "failed")
        )
    }

    // MARK: - Denial

    func testDeniedConnectionGetsTheInitializeErrorAndThenEndOfFile() async throws {
        var descriptors: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let (serverEnd, clientEnd) = (descriptors[0], descriptors[1])
        defer { close(clientEnd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientEnd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let server = MCP.Server(name: "Test", version: "1.0", capabilities: .init(tools: .init()))
        let transport = SocketTransport(descriptor: serverEnd)
        let gate = ConnectionApprovalGate()
        try await server.start(
            transport: transport,
            gate: gate,
            admit: { _ -> Bool? in
                await transport.disconnectAfterDenial()
                return nil
            },
            registerHandlers: { _ in XCTFail("A denied connection gets no handlers") }
        )

        let initialize =
            #"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-06-18","#
            + #""capabilities":{},"clientInfo":{"name":"Command Line","version":"1"}}}"# + "\n"
            + #"{"jsonrpc":"2.0","id":8,"method":"tools/list"}"# + "\n"
        let bytes = Array(initialize.utf8)
        XCTAssertEqual(write(clientEnd, bytes, bytes.count), bytes.count)

        let received = await Task.detached { () -> Data in
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(clientEnd, &buffer, buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer[..<count])
            }
            return data
        }.value

        // The denial is the last message before end of file.
        // An error for the other request can come before it.
        let responses = try received.split(separator: UInt8(ascii: "\n")).map {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
        XCTAssertTrue(responses.allSatisfy { $0["result"] == nil })
        let denial = try XCTUnwrap(responses.last)
        XCTAssertEqual(denial["id"] as? Int, 7)
        XCTAssertEqual((denial["error"] as? [String: Any])?["code"] as? Int, MCPError.connectionClosed.code)
        let isApproved = await gate.isApproved
        XCTAssertFalse(isApproved)
        await server.stop()
    }
}
