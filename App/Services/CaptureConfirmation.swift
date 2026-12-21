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

    /// `target` says what the screenshot shows, such as one window of an app.
    static func screenshot(target: String, clientName: String?) -> OutboundConfirmationRequest {
        OutboundConfirmationRequest(
            action: "Take Screenshot",
            clientName: clientName,
            details: [.init(label: "Captures", value: target)]
        )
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
