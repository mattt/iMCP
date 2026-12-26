import Darwin
import ServiceLifecycle

/// Errors thrown by ``StdioProxy`` I/O handlers.
enum StdioProxyError: Swift.Error {
    case connectionClosed
}

/// Chooses whether `imcp-server` should exit or retry after a stdio-proxy session.
enum MCPServiceLoop {
    enum Decision: Equatable {
        case terminate
        case reconnect(seconds: Double)
    }

    /// Returns the next action after a proxy session ends.
    ///
    /// A `nil` error means the proxy returned normally, which happens when the
    /// MCP client closed stdin. Reconnecting in that state opens and drops
    /// connections to the app in a tight loop until the process is killed.
    ///
    /// After the proxy reads anything from the client,
    /// the session belongs to the connection that carried it.
    /// The app approves a connection when the client initializes,
    /// and a new connection has no approval,
    /// so the client's later requests would fail on it.
    /// `imcp-server` exits instead, so that the client starts it again
    /// and initializes a new connection, which asks for approval.
    ///
    /// - Parameters:
    ///   - error: The error that ended the session, if any.
    ///   - hasReadClientInput: Whether the proxy read anything from stdin.
    static func decision(error: (any Error)?, hasReadClientInput: Bool) -> Decision {
        guard let error, !hasReadClientInput else {
            return .terminate
        }

        if error is CancellationError || error is MCPStdinFrames.Failure {
            return .terminate
        }

        if let proxyError = error as? StdioProxyError {
            switch proxyError {
            case .connectionClosed:
                return .terminate
            }
        }

        return .reconnect(seconds: 5)
    }
}

/// The retry loop of `imcp-server`, with its system calls passed in, so that tests can drive it.
///
/// Each attempt gathers a new hello, with fresh evidence about the client,
/// before it opens the connection,
/// so that the collection doesn't count against the app's deadline for the hello.
struct MCPConnectionLoop<Hello, Connection> {
    /// What the loop reports, for the log.
    enum Event {
        /// No socket to connect to, or the connection failed. Reported once until a connection opens.
        case unavailable(LocalSocket.Error)
        /// The process that listens at the socket isn't a signed copy of iMCP.
        case untrusted(CodeRequirement.UntrustedPeer)
        /// Another error ended the attempt.
        case failed(any Error)
    }

    var isShuttingDown: () -> Bool
    /// Whether a socket exists at a path where the app listens.
    var socketExists: () -> Bool
    var makeHello: () async -> Hello
    var connect: () throws -> Connection
    /// Runs a session on a connection, and returns what to do when it ends.
    var session: (Connection, Hello) async throws -> MCPServiceLoop.Decision
    var report: (Event) async -> Void
    var sleep: (Double) async throws -> Void

    /// Connects until a session ends the loop, or until the service group shuts down,
    /// which ends an open session or a wait between attempts.
    func run() async throws {
        do {
            try await cancelWhenGracefulShutdown { try await connectUntilDone() }
        } catch is CancellationError where isShuttingDown() {
            // The shutdown ended a wait.
        }
    }

    private func connectUntilDone() async throws {
        var hasReportedUnavailable = false
        while !isShuttingDown() {
            do {
                // While no socket exists, the connection can't succeed, so skip the collection.
                guard socketExists() else {
                    throw LocalSocket.Error.posix(call: "connect", code: ENOENT)
                }
                let hello = await makeHello()
                try Task.checkCancellation()
                let connection = try connect()
                hasReportedUnavailable = false
                switch try await session(connection, hello) {
                case .terminate:
                    return
                case .reconnect(let seconds):
                    try await sleep(seconds)
                }
            } catch let error as CancellationError {
                throw error
            } catch let error as CodeRequirement.UntrustedPeer {
                await report(.untrusted(error))
                try await sleep(5)
            } catch let error as LocalSocket.Error {
                // Report once while the app isn't running, then keep trying quietly.
                if !hasReportedUnavailable {
                    hasReportedUnavailable = true
                    await report(.unavailable(error))
                }
                try await sleep(2)
            } catch {
                await report(.failed(error))
                try await sleep(5)
            }
        }
    }
}
