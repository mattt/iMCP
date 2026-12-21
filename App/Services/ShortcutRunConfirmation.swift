import Foundation

/// What `shortcuts_run` asks before it runs a shortcut.
///
/// A shortcut can do anything that Shortcuts can,
/// so the person approves each run in iMCP's confirmation window.
enum ShortcutRunConfirmation {
    /// How many characters of the input the window shows.
    static let inputLength = 10_000

    /// The "Input" row tells no input from empty text and says whether the window shows all of it.
    /// The input itself is in the window's body, exactly as the shortcut receives it,
    /// so its line breaks, spaces, and other characters are shown rather than collapsed.
    static func request(name: String, input: String?, clientName: String?) -> OutboundConfirmationRequest {
        let summary: String
        var body: String?
        switch input {
        case nil:
            summary = "None"
        case let input? where input.isEmpty:
            summary = "Empty text"
        case let input?:
            let count = input.count
            let characters = count == 1 ? "1 character" : "\(count) characters"
            if count > inputLength {
                summary = "\(characters); only the first \(inputLength) are shown below"
                body = String(input.prefix(inputLength))
            } else {
                summary = "\(characters), shown below"
                body = input
            }
        }
        return OutboundConfirmationRequest(
            action: "Run Shortcut",
            clientName: clientName,
            details: [
                .init(label: "Shortcut", value: name),
                .init(label: "Input", value: summary),
            ],
            body: body
        )
    }

    /// Asks the person to approve `request`, then runs the shortcut with `run`
    /// if "Allow tools that make changes" is still on.
    ///
    /// The person can turn the setting off while the window is open,
    /// so it is checked again after approval.
    static func approve<T>(
        _ request: OutboundConfirmationRequest,
        confirmer: any OutboundConfirming,
        areWritesEnabled: () -> Bool,
        run: () async throws -> T
    ) async throws -> T {
        try await confirmer.approve(request) {
            guard areWritesEnabled() else { throw WritesDisabledError(tool: "shortcuts_run") }
            return try await run()
        }
    }
}
