import Darwin
import Foundation
import Logging
import ServiceLifecycle

/// Connects to the menubar app over its Unix domain socket and proxies stdio to it.
actor MCPService: Service {
    private var currentProxy: StdioProxy?

    func run() async throws {
        let loop = MCPConnectionLoop<LocalSocketHello, (descriptor: Int32, path: String)>(
            isShuttingDown: { Task.isShuttingDownGracefully },
            socketExists: { LocalSocket.clientPaths().contains(where: LocalSocket.hasSocket(at:)) },
            makeHello: { await Self.makeHello() },
            connect: {
                // Check the app's code signature before writing anything to the socket.
                try LocalSocket.connect(toFirstOf: LocalSocket.clientPaths(), requiring: CodeRequirement.server)
            },
            session: { connection, hello in try await self.session(on: connection, hello: hello) },
            report: { event in
                switch event {
                case .unavailable(let error):
                    await log.error(
                        "Couldn't connect to iMCP: \(error). Check that iMCP is open and that its server is turned on."
                    )
                case .untrusted(let error):
                    await log.critical("\(error)")
                case .failed(let error):
                    await log.error("Connection error: \(error)")
                    await log.info("Will retry connection in 5 seconds...")
                }
            },
            sleep: { seconds in try await Task.sleep(for: .seconds(seconds)) }
        )
        try await loop.run()
    }

    /// Relays stdio over a connection that passed the code-signing check,
    /// and returns what to do when the session ends.
    private func session(
        on connection: (descriptor: Int32, path: String),
        hello: LocalSocketHello
    ) async throws -> MCPServiceLoop.Decision {
        await log.info("Connected to iMCP at \(connection.path)")
        let proxy = await StdioProxy(socket: connection.descriptor, logger: log)
        self.currentProxy = proxy

        let sessionError: (any Swift.Error)?
        do {
            // Send the client's credential and evidence only to an app that passed the check.
            try await proxy.start(hello: hello.encodedWithinLimit())
            sessionError = nil
        } catch {
            sessionError = error
        }

        let hasReadClientInput = await proxy.hasReadInput
        let decision = MCPServiceLoop.decision(error: sessionError, hasReadClientInput: hasReadClientInput)
        switch decision {
        case .terminate:
            if Task.isShuttingDownGracefully {
                await log.info("Shutting down, closed the connection")
            } else if let sessionError {
                // A new connection wouldn't have this session's approval.
                await log.critical(
                    "Connection error: \(sessionError). Exiting so that the MCP client can start a new session."
                )
            } else {
                await log.critical("Connection closed, terminating...")
            }
        case .reconnect(let seconds):
            if let sessionError {
                await log.error("Connection error: \(sessionError)")
            }
            await log.info("Will retry connection in \(Int(seconds)) seconds...")
        }
        return decision
    }

    /// Returns the hello for one connection attempt,
    /// with the evidence about the app that started this process gathered now.
    ///
    /// Logs only signing facts, never another process's arguments or environment.
    private static func makeHello() async -> LocalSocketHello {
        let clock = ContinuousClock()
        let start = clock.now
        let (hello, result) = await LocalSocketHello.forConnection(
            environment: ProcessInfo.processInfo.environment,
            inspector: SystemProcessInspector()
        )
        let elapsed = start.duration(to: clock.now)
        switch result {
        case .success(let evidence):
            let client = evidence.client
            await log.debug(
                """
                Client: \(client.identifier ?? "unsigned"), team \(client.team ?? "none"), \
                launcher: \(evidence.launcher?.identifier ?? "none"), in \(elapsed)
                """
            )
        case .failure(let reason):
            await log.debug("Sending no client evidence: \(reason)")
        }
        return hello
    }
}
