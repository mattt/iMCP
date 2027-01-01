import MCP

/// Why iMCP refused a tool call without running the tool.
///
/// The reason goes in the `_meta` of the result, beside the text that says the same to a model,
/// so that `imcp` can tell the cases apart. An MCP client ignores it.
enum ToolRefusal: String, CaseIterable, Sendable {
    /// iMCP is turned off.
    case disabled
    /// The service that has the tool is off.
    case serviceOff
    /// The tool is turned off in the service's settings.
    case toolDisabled
    /// The tool changes things, and the service's "Allow tools that make changes" setting is off.
    case writesDisabled
    /// iMCP has no tool with the name.
    case notFound

    /// The key in `_meta`.
    static let metadataKey = "imcp/reason"
}

extension CallTool.Result {
    /// Creates the result for a call that iMCP refused.
    init(refusal: ToolRefusal, text: String) {
        self.init(
            content: [.text(text: text, annotations: nil, _meta: nil)],
            isError: true,
            _meta: Metadata(additionalFields: [ToolRefusal.metadataKey: .string(refusal.rawValue)])
        )
    }

    /// Why iMCP refused the call, if it did.
    var refusal: ToolRefusal? {
        _meta?[ToolRefusal.metadataKey]?.stringValue.flatMap(ToolRefusal.init(rawValue:))
    }
}
