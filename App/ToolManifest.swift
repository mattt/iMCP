import Foundation
import MCP

/// Prints the tools that iMCP has, for the check that `imcp` has a command for each.
///
/// The "Check CLI Commands" build phase runs a copy of the app with the environment variable set.
/// The app then prints and exits before it starts the server, the updater, or any interface.
enum ToolManifest {
    static let environmentVariable = "IMCP_PRINT_TOOL_MANIFEST"

    static var isRequested: Bool {
        ProcessInfo.processInfo.environment[environmentVariable] == "1"
    }

    private struct Entry: Encodable {
        var service: String
        var name: String
        var inputSchema: Value
        var readOnly: Bool?
        var destructive: Bool?
    }

    /// Every service that iMCP can have.
    ///
    /// The registry leaves out Weather in a Debug build and Voicemail on an earlier macOS,
    /// but `imcp` has their commands everywhere, so every build checks them.
    private static var services: [any Service] {
        let registered = ServiceRegistry.services
        let identifiers = Set(registered.map(\.serviceID))
        let others: [any Service] = [VoicemailService.shared, WeatherService.shared]
        return registered + others.filter { !identifiers.contains($0.serviceID) }
    }

    /// Prints the manifest as JSON on standard output, and exits.
    static func printAndExit() -> Never {
        do {
            let entries = try services.flatMap { service in
                try service.tools.map { tool in
                    Entry(
                        service: service.serviceID,
                        name: tool.name,
                        inputSchema: try Value(tool.inputSchema),
                        readOnly: tool.annotations.readOnlyHint,
                        destructive: tool.annotations.destructiveHint
                    )
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileHandle.standardOutput.write(contentsOf: encoder.encode(["tools": entries]))
            exit(EXIT_SUCCESS)
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("error: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
