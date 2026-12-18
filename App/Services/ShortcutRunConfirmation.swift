import Foundation

/// What `shortcuts_run` asks before it runs a shortcut.
///
/// A shortcut can do anything that Shortcuts can,
/// so the person approves each run in iMCP's confirmation window.
enum ShortcutRunConfirmation {
    /// How much of the input the window shows.
    static let inputLength = 300

    static func request(name: String, input: String?, clientName: String?) -> OutboundConfirmationRequest {
        var details: [OutboundConfirmationRequest.Detail] = [.init(label: "Shortcut", value: name)]
        if let input, !input.isEmpty {
            details.append(.init(label: "Input", value: input, maxLength: inputLength))
        }
        return OutboundConfirmationRequest(action: "Run Shortcut", clientName: clientName, details: details)
    }
}
