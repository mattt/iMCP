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
