import ArgumentParser
import Darwin
import Foundation
import MCP
import XCTest

/// A credential store in memory, in place of the login Keychain.
final class FakeCredentialStore: CredentialStore {
    struct Failure: Error {}

    var credential: String?
    var failsToSave = false

    init(_ credential: String? = nil) {
        self.credential = credential
    }

    func load() throws -> String? { credential }

    func save(_ credential: String) throws {
        if failsToSave { throw Failure() }
        self.credential = credential
    }

    func delete() throws { credential = nil }
}

/// The app's side of the socket, built from the app's own transport, approval gate, and credential store.
///
/// It listens on a real socket in a temporary directory, without the code-signing check,
/// which a test process can't pass. It never touches the installed app.
final class StubApp: @unchecked Sendable {
    typealias ToolHandler = @Sendable (CallTool.Parameters) -> CallTool.Result

    let path: String
    private let listener: Int32
    private let store: ClientCredentialStore
    private let tools: [String]
    private let handler: ToolHandler
    private let lock = NSLock()
    private var _hellos: [LocalSocketHello] = []
    private var _calls: [CallTool.Parameters] = []

    /// Which app answers a login.
    enum LoginProtocol {
        /// The app sends the code of its dialog, and then the answer.
        case code
        /// The app sends this line in place of the code.
        case first(LocalSocketReply)
        /// The app takes the login and never answers.
        case silent
    }

    var loginProtocol = LoginProtocol.code

    /// Whether the app takes only the hello of `imcp-server` and closes any other connection,
    /// as iMCP 1.10.0 and earlier do.
    var isFromBeforeCommands = false

    private var _dialogs: [ClientCredentialStore.Request] = []
    /// The requests that the app showed in a dialog for a login.
    var dialogs: [ClientCredentialStore.Request] { lock.withLock { _dialogs } }

    /// How the person answers a login.
    var loginOutcome: CommandLineClient.LoginOutcome?

    var hellos: [LocalSocketHello] { lock.withLock { _hellos } }
    var calls: [CallTool.Parameters] { lock.withLock { _calls } }

    @MainActor
    init(tools: [String] = [], handler: @escaping ToolHandler = { _ in .init(content: [], isError: false) }) throws {
        // The path of a socket has to be short.
        let directory = "/tmp/imcp-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false)
        path = directory + "/s"
        self.tools = tools
        self.handler = handler
        store = ClientCredentialStore(
            storage: InMemoryClientRecordStorage(),
            defaults: UserDefaults(suiteName: "imcp-stub-\(UUID().uuidString)")!
        )
        listener = try LocalSocket.makeSocket()
        var address = try LocalSocket.address(for: path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0, listen(listener, 8) == 0 else { throw LocalSocket.Error.posix(call: "bind", code: errno) }
        let descriptor = listener
        Thread.detachNewThread { [weak self] in
            while let connection = try? LocalSocket.accept(descriptor) {
                guard let self else { return void(close(connection)) }
                self.serve(connection)
            }
        }
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    /// Returns a credential that the app trusts.
    @MainActor
    func trustedCredential() throws -> String { try store.login().credential }

    @MainActor
    func trusts(_ credential: String?) -> Bool { store.recordWithoutPrompt(credential: credential) != nil }

    /// How many clients the app trusts.
    @MainActor
    var trustedCount: Int { store.trustedRecords.count }

    private func serve(_ descriptor: Int32) {
        guard let line = try? LocalSocket.readLine(from: descriptor, maximumLength: 1024, timeout: .seconds(5)),
            let hello = try? LocalSocketHello.decode(line)
        else { return void(close(descriptor)) }
        lock.withLock { _hellos.append(hello) }
        if isFromBeforeCommands, hello.version != 1 { return void(close(descriptor)) }
        Task { @MainActor in
            var sessions = CredentialSessions()
            switch hello.purpose {
            case .login(showsCode: false):
                close(descriptor)
            case .login(showsCode: true):
                switch loginProtocol {
                case .code:
                    // The app refuses these without a dialog.
                    if loginOutcome == .busy || loginOutcome == .disabled { break }
                    let code = LoginCode.generate()
                    lock.withLock { _dialogs.append(store.loginRequest(code: code)) }
                    _ = LocalSocketReply(code: code.digits).write(to: descriptor)
                case .first(let reply):
                    _ = reply.write(to: descriptor)
                case .silent:
                    let line = await Task.detached {
                        try? LocalSocket.readLine(from: descriptor, maximumLength: 1024, timeout: .seconds(5))
                    }.value
                    XCTAssertNil(line, "The command closes the connection")
                    close(descriptor)
                    return
                }
                var outcome = loginOutcome ?? .denied
                if case .approved = outcome {
                    outcome = (try? store.login()).map { .approved(credential: $0.credential) } ?? .failed
                }
                guard case .approved(let credential) = outcome else {
                    _ = outcome.reply.write(to: descriptor)
                    close(descriptor)
                    return
                }
                let isSaved = await Task.detached { CommandLineClient.deliver(credential, to: descriptor) }.value
                if isSaved, let result = store.completeLogin(credential: credential, sessions: &sessions) {
                    _ = LocalSocketReply(revoked: result.removedEarlier, saved: true).write(to: descriptor)
                } else {
                    _ = store.logout(credential: credential, sessions: &sessions)
                }
                close(descriptor)
            case .logout:
                let removal = store.logout(credential: hello.credential, sessions: &sessions)
                _ = CommandLineClient.logoutReply(revoked: removal != nil, error: nil).write(to: descriptor)
                close(descriptor)
            case .session(let prompts):
                XCTAssertFalse(prompts, "A command must never open a dialog")
                await serveSession(descriptor, isApproved: trusts(hello.credential))
            case nil:
                close(descriptor)
            }
        }
    }

    private func serveSession(_ descriptor: Int32, isApproved: Bool) async {
        let server = MCP.Server(name: "iMCP", version: "9.9.9", capabilities: .init(tools: .init(listChanged: true)))
        let transport = SocketTransport(descriptor: descriptor)
        let gate = ConnectionApprovalGate()
        try? await server.start(
            transport: transport,
            gate: gate,
            admit: { _ -> Bool? in
                guard isApproved else {
                    await transport.disconnectAfterDenial()
                    return nil
                }
                return true
            },
            registerHandlers: { [tools, handler] _ in
                await server.withApprovedMethodHandler(ListTools.self, gate: gate) { _ in
                    ListTools.Result(tools: tools.map { .init(name: $0, description: "", inputSchema: .object([:])) })
                }
                await server.withApprovedMethodHandler(CallTool.self, gate: gate) { parameters in
                    self.record(parameters)
                    // The app can send a notification before its answer.
                    _ = try? await server.notify(ToolListChangedNotification.message(), ifApprovedBy: gate)
                    return handler(parameters)
                }
            }
        )
    }

    private func record(_ call: CallTool.Parameters) {
        lock.withLock { _calls.append(call) }
    }
}

private func void(_: Int32) {}

/// What a command did.
struct CommandOutcome {
    var exitCode: Int32
    var output: Data
    var errors: String

    var text: String { String(decoding: output, as: UTF8.self) }
}

/// Runs a command line in a test environment.
///
/// Commands block, so they run on their own thread while the stub app answers.
struct CommandRunner {
    var credentials = FakeCredentialStore()
    var variables: [String: String] = [:]
    var isOutputTerminal = false
    var isInputTerminal = false
    var input = Data()
    var answer: String?
    var connect: () throws -> Int32 = { throw LocalSocket.Error.posix(call: "connect", code: ENOENT) }

    init(app: StubApp? = nil, credential: String? = nil) {
        credentials.credential = credential
        if let path = app?.path {
            connect = { try LocalSocket.connect(to: path) }
        }
    }

    func run(_ arguments: String...) async -> CommandOutcome {
        await run(arguments)
    }

    func run(_ arguments: [String]) async -> CommandOutcome {
        nonisolated(unsafe) let runner = self
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: runner.runBlocking(arguments)) }
        }
    }

    private func runBlocking(_ arguments: [String]) -> CommandOutcome {
        var outcome = CommandOutcome(exitCode: 0, output: Data(), errors: "")
        CommandEnvironment.current = CommandEnvironment(
            variables: variables,
            isOutputTerminal: isOutputTerminal,
            isInputTerminal: isInputTerminal,
            terminalWidth: isOutputTerminal ? 60 : nil,
            write: { outcome.output.append($0) },
            writeError: { outcome.errors += String(decoding: $0, as: UTF8.self) },
            readInput: { input },
            readLine: { answer },
            connect: connect,
            credentials: credentials
        )
        do {
            var command = try Root.parseAsRoot(arguments)
            try command.run()
        } catch {
            outcome.exitCode = Root.exitCode(for: error).rawValue
            if !(error is ExitCode) { outcome.errors += Root.message(for: error) }
        }
        return outcome
    }
}
