import Foundation

@preconcurrency
protocol Service {
    @ToolBuilder var tools: [Tool] { get }

    var isActivated: Bool { get async }
    func activate() async throws

    /// Whether the service's write tools are on until the person chooses in Settings.
    ///
    /// Services that had write tools before the "Allow tools that make changes" setting existed keep them on,
    /// so an update changes nothing for the people using them.
    /// A service whose write tools are new turns this off.
    /// See `ServiceWrites`.
    var writesEnabledByDefault: Bool { get }
}

extension Service {
    var isActivated: Bool {
        get async {
            return true
        }
    }

    func activate() async throws {}

    var writesEnabledByDefault: Bool { true }

    func call(
        tool name: String,
        with arguments: [String: Value],
        defaults: UserDefaults = .standard
    ) async throws -> Value? {
        for tool in tools where tool.name == name {
            if tool.isWrite, !areWritesEnabled(defaults: defaults) { throw WritesDisabledError(tool: name) }
            return try await tool.callAsFunction(arguments)
        }

        return nil
    }
}

/// The tool names that the log can show to anyone who can read it.
///
/// A client can send any text as a tool name,
/// so the log names only the tools that iMCP has, whether they're on or off.
struct LoggableToolNames: Sendable {
    private let names: Set<String>

    init(services: [any Service]) {
        names = Set(services.flatMap { $0.tools.map(\.name) })
    }

    /// Returns `name` if iMCP has that tool, or else a fixed text.
    func label(for name: String) -> String {
        names.contains(name) ? name : "unknown tool"
    }
}

@resultBuilder
struct ToolBuilder {
    static func buildExpression(_ tool: Tool) -> [Tool] { [tool] }

    /// A service can list a group of tools that another file builds.
    static func buildExpression(_ tools: [Tool]) -> [Tool] { tools }

    static func buildBlock(_ groups: [Tool]...) -> [Tool] {
        groups.flatMap { $0 }
    }
}
