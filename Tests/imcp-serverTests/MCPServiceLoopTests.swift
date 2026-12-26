import Logging
import ServiceLifecycle
import SystemPackage
import XCTest

final class MCPServiceLoopTests: XCTestCase {

    /// Stdin EOF used to complete `proxy.start()` without throwing, and the
    /// service loop treated that as a reason to connect to the app again.
    /// With stdin already closed, that reconnects until crash.
    func testSuccessfulProxyReturnTerminates() {
        XCTAssertEqual(MCPServiceLoop.decision(error: nil, hasReadClientInput: false), .terminate)
    }

    func testStdinOrNetworkCloseTerminates() {
        XCTAssertEqual(
            MCPServiceLoop.decision(error: StdioProxyError.connectionClosed, hasReadClientInput: false),
            .terminate
        )
    }

    func testCancellationTerminates() {
        XCTAssertEqual(
            MCPServiceLoop.decision(error: CancellationError(), hasReadClientInput: false),
            .terminate
        )
    }

    func testUnexpectedErrorBeforeClientInputReconnectsAfterBackoff() {
        struct Unexpected: Error {}
        XCTAssertEqual(
            MCPServiceLoop.decision(error: Unexpected(), hasReadClientInput: false),
            .reconnect(seconds: 5)
        )
    }

    /// The app approved the connection that carried the client's initialize request.
    /// A new connection has no approval,
    /// so continuing the session on it would fail the client's later requests.
    func testUnexpectedErrorAfterClientInputTerminates() {
        struct Unexpected: Error {}
        XCTAssertEqual(
            MCPServiceLoop.decision(error: Unexpected(), hasReadClientInput: true),
            .terminate
        )
    }

    // MARK: - Retry loop

    private final class Recorder {
        var hellos = 0
        var connections = 0
        var sessions: [Int] = []
        var sleeps: [Double] = []
        var reports = 0
        var socketChecks = 0
    }

    private func loop(
        _ recorder: Recorder,
        socketExists: @escaping () -> Bool = { true },
        connect: @escaping (Int) throws -> Int
    ) -> MCPConnectionLoop<Int, Int> {
        MCPConnectionLoop(
            isShuttingDown: { false },
            socketExists: {
                recorder.socketChecks += 1
                return socketExists()
            },
            makeHello: {
                recorder.hellos += 1
                return recorder.hellos
            },
            connect: {
                recorder.connections += 1
                return try connect(recorder.connections)
            },
            session: { _, hello in
                recorder.sessions.append(hello)
                return .terminate
            },
            report: { _ in recorder.reports += 1 },
            sleep: { recorder.sleeps.append($0) }
        )
    }

    /// The loop gathers a new hello for each attempt, so a retry doesn't send an old report.
    func testRetryGathersANewHello() async throws {
        let recorder = Recorder()
        try await loop(recorder) { attempt in
            guard attempt > 2 else { throw LocalSocket.Error.posix(call: "connect", code: ECONNREFUSED) }
            return attempt
        }.run()

        XCTAssertEqual(recorder.hellos, 3)
        XCTAssertEqual(recorder.sessions, [3])
        XCTAssertEqual(recorder.sleeps, [2, 2])
        // The app being unavailable is reported once.
        XCTAssertEqual(recorder.reports, 1)
    }

    /// Without a socket, the loop doesn't gather a hello.
    func testNoSocketSkipsTheHello() async throws {
        let recorder = Recorder()
        try await loop(recorder, socketExists: { recorder.socketChecks > 2 }) { $0 }.run()

        XCTAssertEqual(recorder.hellos, 1)
        XCTAssertEqual(recorder.connections, 1)
        XCTAssertEqual(recorder.sessions, [1])
        XCTAssertEqual(recorder.sleeps, [2, 2])
    }

    // MARK: - Shutdown

    /// The service of `imcp-server`, with a loop that a test provides.
    private struct LoopService: ServiceLifecycle.Service {
        let run: @Sendable () async throws -> Void

        func run() async throws { try await run() }
    }

    /// A log handler that keeps the messages which a release build of `imcp-server` writes to stderr.
    private struct ReleaseLog: LogHandler {
        final class Messages: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [String] = []

            var all: [String] { lock.withLock { stored } }

            func append(_ message: String) { lock.withLock { stored.append(message) } }
        }

        let messages: Messages
        var logLevel = Logger.Level.warning
        var metadata: Logger.Metadata = [:]

        subscript(metadataKey key: String) -> Logger.Metadata.Value? {
            get { metadata[key] }
            set { metadata[key] = newValue }
        }

        func log(
            level: Logger.Level,
            message: Logger.Message,
            metadata: Logger.Metadata?,
            source: String,
            file: String,
            function: String,
            line: UInt
        ) {
            messages.append("\(message)")
        }
    }

    /// A session of `imcp-server` between an MCP client and the app, both played by the test.
    /// The client keeps stdin open and reads nothing unless the test does so.
    private final class Session: @unchecked Sendable {
        /// The size of the line that `fillOutput()` sends, which is more than a pipe holds.
        static let lineLength = 256 * 1024

        let app: Int32
        let messages = ReleaseLog.Messages()
        private let socket: Int32
        private let input: (readEnd: FileDescriptor, writeEnd: FileDescriptor)
        private let output: (readEnd: FileDescriptor, writeEnd: FileDescriptor)
        private var isInputClosed = false

        init() throws {
            var sockets: [Int32] = [-1, -1]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
            app = sockets[0]
            socket = sockets[1]
            input = try FileDescriptor.pipe()
            output = try FileDescriptor.pipe()
            _ = fcntl(app, F_SETFL, O_NONBLOCK)
            _ = fcntl(app, F_SETNOSIGPIPE, 1)
            _ = fcntl(output.readEnd.rawValue, F_SETFL, O_NONBLOCK)
            _ = fcntl(output.writeEnd.rawValue, F_SETNOSIGPIPE, 1)
        }

        /// The service, whose session relays stdio as `MCPService` does.
        var service: LoopService {
            LoopService { [self] in
                try await MCPConnectionLoop<Data, Int32>(
                    isShuttingDown: { Task.isShuttingDownGracefully },
                    socketExists: { true },
                    makeHello: { Data("hello\n".utf8) },
                    connect: { [self] in socket },
                    session: { [self] socket, hello in
                        let logger = Logger(label: "test") { _ in ReleaseLog(messages: messages) }
                        let proxy = StdioProxy(
                            socket: socket,
                            input: input.readEnd,
                            output: output.writeEnd,
                            logger: logger
                        )
                        do {
                            try await proxy.start(hello: hello)
                            return MCPServiceLoop.decision(error: nil, hasReadClientInput: false)
                        } catch {
                            return MCPServiceLoop.decision(error: error, hasReadClientInput: false)
                        }
                    },
                    report: { XCTFail("Unexpected report: \($0)") },
                    sleep: { try await Task.sleep(for: .seconds($0)) }
                ).run()
            }
        }

        /// Waits up to five seconds for the hello, after which the session is open.
        func waitUntilOpen() async throws {
            var byte: UInt8 = 0
            for _ in 0 ..< 500 {
                if read(app, &byte, 1) == 1 { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("The session sent no hello")
        }

        /// Sends a line from the app that is longer than a pipe holds, and waits for the pipe to fill.
        func fillOutput() async throws {
            let line = [UInt8](repeating: UInt8(ascii: "x"), count: Self.lineLength - 1) + [UInt8(ascii: "\n")]
            var sent = 0
            for _ in 0 ..< 500 where sent < line.count {
                let count = line[sent...].withUnsafeBytes { write(app, $0.baseAddress, min($0.count, 4096)) }
                if count > 0 { sent += count } else { try await Task.sleep(for: .milliseconds(10)) }
            }
            XCTAssertEqual(sent, line.count)
            // The pipe is full when the number of bytes in it stays the same.
            let bytesInPipe: UInt = 0x4004_667F  // FIONREAD, a macro that Swift doesn't import
            var last: Int32 = 0
            var unchanged = 0
            for _ in 0 ..< 500 where unchanged < 20 {
                try await Task.sleep(for: .milliseconds(10))
                var count: Int32 = 0
                _ = ioctl(output.readEnd.rawValue, bytesInPipe, &count)
                unchanged = count > 0 && count == last ? unchanged + 1 : 0
                last = count
            }
            XCTAssertEqual(unchanged, 20, "The pipe didn't fill")
        }

        /// Reads stdout as a client does, until a line ends or nothing arrives for half a second.
        func readLine() async throws -> [UInt8] {
            var line: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            var emptyReads = 0
            while line.last != UInt8(ascii: "\n"), emptyReads < 50 {
                let count = read(output.readEnd.rawValue, &buffer, buffer.count)
                if count > 0 {
                    line += buffer[..<count]
                    emptyReads = 0
                } else {
                    emptyReads += 1
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            return line
        }

        /// Closes stdin, as a client does when it ends a session.
        func closeInput() {
            guard !isInputClosed else { return }
            isInputClosed = true
            try? input.writeEnd.close()
        }

        /// Reads what is left on the socket, and returns whether `imcp-server` closed its end within two seconds.
        func isClosed() async throws -> Bool {
            var buffer = [UInt8](repeating: 0, count: 4096)
            for _ in 0 ..< 200 {
                let count = read(app, &buffer, buffer.count)
                if count == 0 { return true }
                if count < 0 { try await Task.sleep(for: .milliseconds(10)) }
            }
            return false
        }

        /// Ends the session as an MCP client does, and closes the test's descriptors.
        func close() {
            closeInput()
            try? output.readEnd.close()
            Darwin.close(app)
        }
    }

    /// Runs `service` in a group configured as in `CLI/main.swift`,
    /// starts a graceful shutdown as SIGTERM does once `ready` returns,
    /// and checks that the group ends without an error within two seconds.
    private func assertShutdownEnds(
        _ service: LoopService,
        after ready: () async throws -> Void,
        cleanup: () async throws -> Void = {},
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let group = ServiceGroup(
            configuration: .init(
                services: [
                    .init(
                        service: service,
                        successTerminationBehavior: .gracefullyShutdownGroup,
                        failureTerminationBehavior: .gracefullyShutdownGroup
                    )
                ],
                logger: Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }
            )
        )
        let ended = expectation(description: "The group ended")
        let run = Task {
            defer { ended.fulfill() }
            try await group.run()
        }
        try await ready()
        await group.triggerGracefulShutdown()
        let result = await XCTWaiter().fulfillment(of: [ended], timeout: 2)
        XCTAssertEqual(result, .completed, "The shutdown didn't end the service", file: file, line: line)
        try await cleanup()
        run.cancel()
        try await run.value
    }

    /// A client can send SIGTERM and keep stdin open.
    func testShutdownEndsAnOpenSession() async throws {
        let session = try Session()
        try await assertShutdownEnds(session.service) {
            try await session.waitUntilOpen()
        } cleanup: {
            let isClosed = try await session.isClosed()
            XCTAssertTrue(isClosed)
            session.close()
        }
    }

    /// A client can stop reading in the middle of a long result, which fills the pipe.
    func testShutdownEndsASessionWhoseClientStoppedReading() async throws {
        let session = try Session()
        try await assertShutdownEnds(session.service) {
            try await session.waitUntilOpen()
            try await session.fillOutput()
        } cleanup: {
            let isClosed = try await session.isClosed()
            XCTAssertTrue(isClosed)
            session.close()
        }
    }

    /// A client can close stdin before it has read the whole result.
    func testClosingStdinDeliversTheRestOfAResult() async throws {
        let session = try Session()
        let run = Task { try await session.service.run() }
        try await session.waitUntilOpen()
        try await session.fillOutput()

        session.closeInput()
        // The session handles the end of stdin while the pipe is still full.
        try await Task.sleep(for: .milliseconds(200))
        let line = try await session.readLine()
        XCTAssertEqual(line.count, Session.lineLength)
        XCTAssertEqual(line.last, UInt8(ascii: "\n"))

        try await run.value
        session.close()
    }

    /// A client can send SIGTERM before it has read the whole result.
    func testShutdownDeliversTheRestOfAResult() async throws {
        let session = try Session()
        var reader: Task<[UInt8], Error>?
        try await assertShutdownEnds(session.service) {
            try await session.waitUntilOpen()
            try await session.fillOutput()
            reader = Task {
                try await Task.sleep(for: .milliseconds(200))
                return try await session.readLine()
            }
        } cleanup: {
            let line = try await reader?.value
            XCTAssertEqual(line?.count, Session.lineLength)
            XCTAssertEqual(line?.last, UInt8(ascii: "\n"))
            session.close()
        }
    }

    /// A shutdown is normal, so a release build writes nothing about it to stderr.
    func testShutdownLogsNoError() async throws {
        let session = try Session()
        try await assertShutdownEnds(session.service) {
            try await session.waitUntilOpen()
        } cleanup: {
            session.close()
        }
        XCTAssertEqual(session.messages.all, [])
    }

    /// While the app isn't running, the loop waits between attempts.
    func testShutdownEndsTheWaitForTheApp() async throws {
        let waiting = expectation(description: "The loop waits")
        let service = LoopService {
            try await MCPConnectionLoop<Int, Int>(
                isShuttingDown: { Task.isShuttingDownGracefully },
                socketExists: { false },
                makeHello: { 0 },
                connect: { 0 },
                session: { _, _ in .terminate },
                report: { event in
                    guard case .unavailable = event else { return XCTFail("Unexpected report: \(event)") }
                },
                sleep: { _ in
                    waiting.fulfill()
                    try await Task.sleep(for: .seconds(5))
                }
            ).run()
        }
        try await assertShutdownEnds(service) {
            await fulfillment(of: [waiting], timeout: 5)
        }
    }

    func testOnlySocketsCount() throws {
        let directory = "/tmp/imcp-loop-\(getpid())-\(UInt32.random(in: 0 ... .max))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let file = directory + "/file.sock"
        FileManager.default.createFile(atPath: file, contents: Data())
        XCTAssertFalse(LocalSocket.hasSocket(at: file))
        XCTAssertFalse(LocalSocket.hasSocket(at: directory + "/missing.sock"))

        let socket = directory + "/real.sock"
        let listener = try LocalSocket.listen(at: socket) { _ in false }
        defer { close(listener) }
        XCTAssertTrue(LocalSocket.hasSocket(at: socket))

        let link = directory + "/link.sock"
        XCTAssertEqual(symlink(socket, link), 0)
        XCTAssertTrue(LocalSocket.hasSocket(at: link))
    }
}
