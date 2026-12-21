import Foundation
import MCP

/// How the camera, microphone, and screen tools are marked, and what they ask before they capture.
///
/// A capture records the room or the screen, so these tools aren't read-only:
/// they need Capture's "Allow tools that make changes",
/// and the person approves each capture in iMCP's confirmation window.
enum CaptureConfirmation {
    /// The annotations of a capture tool.
    static func annotations(title: String) -> MCP.Tool.Annotations {
        .init(
            title: title,
            readOnlyHint: false,
            destructiveHint: false,
            idempotentHint: false,
            openWorldHint: false
        )
    }

    static func picture(camera: String, delay: Double, clientName: String?) -> OutboundConfirmationRequest {
        OutboundConfirmationRequest(
            action: "Take Picture",
            clientName: clientName,
            details: [
                .init(label: "Camera", value: camera),
                .init(label: "Delay", value: seconds(delay)),
            ]
        )
    }

    /// `currentInput` is the name of the system's input device while the window is open, if there is one.
    ///
    /// The recording uses the system's input when it starts,
    /// which can change while the window is open, such as when a headset disconnects,
    /// so the window describes the input that way and gives the current name only as the current one.
    static func audio(currentInput: String?, duration: Double, clientName: String?) -> OutboundConfirmationRequest {
        let microphone =
            if let currentInput, !currentInput.isEmpty {
                "The system input when recording starts, now \"\(currentInput)\""
            } else {
                "The system input when recording starts"
            }
        return OutboundConfirmationRequest(
            action: "Record Audio",
            clientName: clientName,
            details: [
                .init(label: "Microphone", value: microphone),
                .init(label: "Length", value: seconds(duration)),
            ]
        )
    }

    /// What a screenshot shows.
    enum ScreenshotTarget: Equatable {
        /// The whole screen of a display.
        case display(id: UInt32)
        /// One window. `app` is the name of the app that owns it, if known.
        case window(id: UInt32, app: String?, title: String?)
        /// The on-screen windows of an app, as they appear on one display.
        case application(name: String, bundleID: String, displayID: UInt32)
    }

    /// The app and the window ID come before a window's title,
    /// in rows of their own, so a long title can't push them out of view.
    static func screenshot(_ target: ScreenshotTarget, clientName: String?) -> OutboundConfirmationRequest {
        let details: [OutboundConfirmationRequest.Detail]
        switch target {
        case .display(let id):
            details = [.init(label: "Captures", value: "The whole screen of display \(id)")]
        case .window(let id, let app, let title):
            var rows: [OutboundConfirmationRequest.Detail] = [
                .init(label: "Captures", value: "One window"),
                .init(label: "App", value: app.flatMap { $0.isEmpty ? nil : $0 } ?? "An unknown app"),
                .init(label: "Window ID", value: String(id), isIdentifier: true),
            ]
            if let title, !title.isEmpty {
                rows.append(.init(label: "Title", value: title))
            }
            details = rows
        case .application(let name, let bundleID, let displayID):
            details = [
                .init(label: "Captures", value: "The app's on-screen windows on display \(displayID)"),
                .init(label: "App", value: name),
                .init(label: "Bundle ID", value: bundleID, isIdentifier: true),
            ]
        }
        return OutboundConfirmationRequest(action: "Take Screenshot", clientName: clientName, details: details)
    }

    /// Asks the person to approve `request`, then checks "Allow tools that make changes" again.
    ///
    /// The person can turn the setting off while the window is open,
    /// so the capture doesn't start unless the setting is still on after approval.
    static func approve(
        _ request: OutboundConfirmationRequest,
        tool: String,
        confirmer: any OutboundConfirming,
        areWritesEnabled: () -> Bool
    ) async throws {
        try await confirmer.approve(request) {
            guard areWritesEnabled() else { throw WritesDisabledError(tool: tool) }
        }
    }

    /// Seconds with at most one decimal place: "1 second", "2.5 seconds".
    static func seconds(_ value: Double) -> String {
        guard value.isFinite else { return "\(value) seconds" }
        let rounded = (value * 10).rounded() / 10
        if rounded == 1 { return "1 second" }
        let text =
            rounded == rounded.rounded() && abs(rounded) < 1e15
            ? String(Int(rounded)) : String(rounded)
        return "\(text) seconds"
    }
}
