import ArgumentParser
import Foundation
import MCP

/// `imcp __check-tools`: compares the commands with the tools that the app has.
///
/// The "Check CLI Commands" build phase runs it. It isn't in the help.
struct CheckToolsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "__check-tools",
        abstract: "Compare the commands with a tool manifest.",
        shouldDisplay: false
    )

    @Argument(help: "The manifest that the app prints with IMCP_PRINT_TOOL_MANIFEST=1, or \"-\" for standard input.")
    var manifest: String

    func run() throws {
        try reportingFailures { environment in
            let data = try environment.readFile(manifest)
            guard let manifest = try? JSONDecoder().decode(ToolManifestDocument.self, from: data) else {
                throw CommandFailure(code: .failure, message: "error: The tool manifest isn't valid.")
            }
            let result = ToolCheck(
                manifest: manifest,
                commands: CommandTable.entries().map { ($0.path.joined(separator: " "), $0.command.uses) },
                toolsWithoutCommands: toolsWithoutCommands
            )
            // Xcode shows lines in this form as issues.
            result.warnings.forEach { environment.printMessage("warning: \($0)") }
            result.errors.forEach { environment.printMessage("error: \($0)") }
            guard result.errors.isEmpty else { throw ExitCode(CommandExitCode.failure.rawValue) }
            try environment.printLine("Checked \(manifest.tools.count) tools.")
        }
    }
}

/// The tools that the app has, as it prints them.
struct ToolManifestDocument: Decodable {
    struct Tool: Decodable {
        var service: String
        var name: String
        var inputSchema: Value

        var properties: Set<String> {
            Set(inputSchema.objectValue?["properties"]?.objectValue?.keys.map { $0 } ?? [])
        }

        var required: [String] {
            inputSchema.objectValue?["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        }
    }

    var tools: [Tool]
}

/// What differs between the commands and the tools.
struct ToolCheck {
    private(set) var errors: [String] = []
    private(set) var warnings: [String] = []

    /// - Parameters:
    ///   - commands: Each command's words and the tools that it calls.
    ///   - toolsWithoutCommands: The tools that have no command yet.
    init(
        manifest: ToolManifestDocument,
        commands: [(name: String, uses: [ToolUse])],
        toolsWithoutCommands: [String]
    ) {
        let tools = Dictionary(manifest.tools.map { ($0.name, $0) }) { first, _ in first }
        let called = Set(commands.flatMap { $0.uses.map(\.tool) })
        let listed = Set(toolsWithoutCommands)

        for tool in manifest.tools where !called.contains(tool.name) && !listed.contains(tool.name) {
            errors.append("The tool \(tool.name) in \(tool.service) has no imcp command.")
        }
        for name in listed.sorted() {
            if tools[name] == nil {
                errors.append("toolsWithoutCommands lists \(name), which isn't a tool.")
            } else if called.contains(name) {
                errors.append("toolsWithoutCommands lists \(name), which has a command. Remove its line.")
            }
        }
        for command in commands {
            for use in command.uses {
                check(use, command: command.name, tool: tools[use.tool])
            }
        }
    }

    private mutating func check(_ use: ToolUse, command: String, tool: ToolManifestDocument.Tool?) {
        guard let tool else {
            errors.append("\"imcp \(command)\" calls \(use.tool), which isn't a tool.")
            return
        }
        for (flag, property) in use.properties.sorted(by: { $0.key < $1.key })
        where !tool.properties.contains(property) {
            errors.append("\"imcp \(command)\" sends \(flag) as \(property), which \(tool.name) doesn't have.")
        }
        for property in use.constants.keys.sorted() where !tool.properties.contains(property) {
            errors.append("\"imcp \(command)\" always sends \(property), which \(tool.name) doesn't have.")
        }
        let sent = Set(use.properties.values).union(use.constants.keys)
        for property in tool.required where !sent.contains(property) {
            warnings.append("\"imcp \(command)\" has no flag for \(property), which \(tool.name) requires.")
        }
    }
}
