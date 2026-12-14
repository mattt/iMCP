import AppKit
import SwiftUI

/// What a person sees after a service fails to turn on:
/// that the service is off, then each failure with its fix
/// and, where the system has one, a button that opens its Privacy & Security pane.
///
/// The menu and the Setup Assistant's Services step both show it.
struct ServiceActivationWarning: View {
    let serviceName: String
    /// Why turning the service on failed, with one failure per line.
    let error: String
    /// What the person does to try again, such as "click the Calendar icon again".
    let retry: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The service is off, stated once. Each failure then gets its own fix.
            Text("\(serviceName) is off.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Self.failures(in: error), id: \.self) { failure in
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.fixText(error: failure, serviceName: serviceName, retry: retry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let paneURL = Self.privacyPaneURL(forMessage: failure, serviceName: serviceName) {
                        Button("Open System Settings…") {
                            NSWorkspace.shared.open(paneURL)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    /// Each failure in an activation error, one per line.
    static func failures(in error: String) -> [String] {
        error.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// The name that a failure's fix addresses, which may be one part of a service.
    ///
    /// Capture is one service with three permissions,
    /// so its failures name the Camera, the Microphone, or Screen Recording instead.
    static func subject(of failure: String, serviceName: String) -> String {
        for part in ["Camera", "Microphone", "Screen recording"] where failure.hasPrefix(part) {
            return part
        }
        return serviceName
    }

    /// One failure and its fix, as two sentences. The disclosure states that the service is off.
    ///
    /// - Parameter retry: What the person does to try again, such as "click the Calendar icon again".
    static func fixText(error: String, serviceName: String, retry: String) -> String {
        let reason = error.hasSuffix(".") ? String(error.dropLast()) : error
        let subject = subject(of: error, serviceName: serviceName)
        if privacyPaneURL(forMessage: error, serviceName: serviceName) != nil {
            return "\(reason). "
                + "Open System Settings > Privacy & Security, turn on iMCP for \(subject), "
                + "then \(retry)."
        }
        return "\(reason). "
            + "\(retry.prefix(1).uppercased() + retry.dropFirst()) to try again."
    }

    /// The Privacy & Security pane for a service, where the system has one.
    ///
    /// Folder-based services (Messages, Mail, Notes, and similar) have no pane:
    /// turning the service on again opens their folder picker instead.
    static func privacyPaneURL(for serviceName: String) -> URL? {
        privacyPaneURL(forMessage: "", serviceName: serviceName)
    }

    /// The pane for one failure, so that each failure in a disclosure opens its own pane.
    static func privacyPaneURL(forMessage message: String, serviceName: String) -> URL? {
        let anchor: String?
        if message.hasPrefix("Camera") {
            anchor = "Privacy_Camera"
        } else if message.hasPrefix("Microphone") {
            anchor = "Privacy_Microphone"
        } else if message.hasPrefix("Screen recording") {
            anchor = "Privacy_ScreenCapture"
        } else {
            switch serviceName {
            case "Calendar": anchor = "Privacy_Calendars"
            case "Capture": anchor = "Privacy_Camera"
            case "Contacts": anchor = "Privacy_Contacts"
            case "Home": anchor = "Privacy_HomeKit"
            case "Location", "Maps": anchor = "Privacy_LocationServices"
            case "Music": anchor = "Privacy_Media"
            case "Reminders": anchor = "Privacy_Reminders"
            default: anchor = nil
            }
        }
        guard let anchor else { return nil }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}
