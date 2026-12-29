import Foundation
import Logging
import ServiceLifecycle

var log = Logger(label: "me.mattt.iMCP.server") { StreamLogHandler.standardError(label: $0) }
#if DEBUG
    log.logLevel = .debug
#else
    log.logLevel = .warning
#endif

/// Relays stdio to the iMCP app until the session ends.
@MainActor
func runProxy() async throws {
    // `.gracefullyShutdownGroup` is load-bearing: `MCPService.run()` returns
    // when the socket connection to the menubar app drops. With the library
    // default of `.cancelGroup`, that return raises `ServiceGroupError` at the
    // top level → Swift runtime fatal error. See ServiceGroupConfigurationTests.
    let lifecycle = ServiceGroup(
        configuration: .init(
            services: [
                .init(
                    service: MCPService(),
                    successTerminationBehavior: .gracefullyShutdownGroup,
                    failureTerminationBehavior: .gracefullyShutdownGroup
                )
            ],
            gracefulShutdownSignals: [.sigint, .sigterm],
            logger: log
        )
    )
    try await lifecycle.run()
}

/// Parses the arguments and runs the command that they name.
///
/// Top-level code chooses the synchronous `main()`, which doesn't run an asynchronous command.
func runCommandLine() async {
    await Root.main()
}

MCPCommand.runProxy = { try await runProxy() }

if Invocation.isProxy(arguments: CommandLine.arguments) {
    // MCP clients start the tool by the name `imcp-server`, and pass no arguments that it reads.
    try await runProxy()
} else {
    // An interrupt cancels a command. Closing the socket cancels its tool call in the app.
    // The signal itself has to end the command, because only then does a shell stop a script's loop.
    // A script starts a command that has `&` with the signal ignored, so restore the default action.
    // The proxy shuts down on its own when it gets the signal.
    signal(SIGINT, SIG_DFL)
    await runCommandLine()
}
