import AppKit
import OSLog
import SwiftUI
import UserNotifications

struct ConnectionApprovalView: View {
    let request: ClientCredentialStore.Request
    let enabledServiceNames: [String]
    let onApprove: (Bool) -> Void  // Bool parameter is for "always allow"
    let onDeny: () -> Void

    /// How long "Allow" stays off after the dialog appears.
    ///
    /// The panel can appear under a click meant for another window.
    static let allowDelay: Duration = .seconds(1)

    @State private var alwaysAllow = false
    @State private var canAllow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppIcon(isUnverified: request.verifiedClient == nil)

            VStack(alignment: .leading, spacing: 4) {
                Text(request.title)
                    .font(.title2)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let client = request.verifiedClient, let publisher = request.verifiedPublisher,
                    let accessibilityLabel = request.verifiedPublisherAccessibilityLabel
                {
                    Label {
                        Text(publisher)
                    } icon: {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }
                    .help("Team \(client.signature.team)")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityValue("Team \(client.signature.team)")
                }
            }

            if let code = request.loginCode {
                LoginCodeView(code: code)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // A login always trusts the command-line client, so it has no checkbox.
            if !request.isLogin {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(request.alwaysAllowLabel, isOn: $alwaysAllow)
                        .toggleStyle(.checkbox)
                    if let note = request.alwaysAllowNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 20)
                    }
                }
            }

            // Neither button is the default, so that Return doesn't answer the dialog.
            HStack(spacing: 12) {
                Spacer()
                Button("Don’t Allow") {
                    onDeny()
                }
                .keyboardShortcut(.cancelAction)

                Button("Allow") {
                    onApprove(alwaysAllow)
                }
                .disabled(!canAllow)
            }
        }
        .task {
            guard (try? await Task.sleep(for: Self.allowDelay)) != nil else { return }
            canAllow = true
        }
        .padding(20)
        .frame(width: 400, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(NSColor.windowBackgroundColor))
    }

    /// The lines between the title and the checkbox.
    private var notes: [String] {
        [
            request.identityNote,
            ClientCredentialStore.Request.servicesNote(for: enabledServiceNames),
            request.sharedAccessNote,
            request.legacyNameNote,
        ].compactMap { $0 }
    }
}

/// The code of a login, which the terminal shows too.
private struct LoginCodeView: View {
    let code: LoginCode

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Login code")
                .foregroundStyle(.secondary)
            Text(code.text)
                .font(.system(.largeTitle, design: .monospaced))
                .fontWeight(.semibold)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Login code")
        .accessibilityValue(code.spokenText)
    }
}

/// iMCP's icon, with a caution badge for a client that iMCP couldn't verify.
private struct AppIcon: View {
    let isUnverified: Bool

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 64, height: 64)
            .overlay(alignment: .bottomTrailing) {
                if isUnverified {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .yellow)
                        .font(.system(size: 24))
                        .offset(x: 4, y: 4)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isUnverified ? "Caution: unverified app" : "iMCP")
    }
}

/// A nonactivating panel normally takes focus only if the clicked view needs keyboard input.
private final class ConnectionApprovalPanel: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow {
            makeKey()
        }
        super.sendEvent(event)
    }
}

@MainActor
class ConnectionApprovalWindowController: NSObject, NSWindowDelegate {
    private var notificationID: String?
    /// Open approval windows, keyed by approval key.
    /// Several clients can ask for approval at once,
    /// so each one gets its own window and its own close path.
    private var windows: [String: NSWindow] = [:]
    /// Deny handlers for windows the user closes with the title bar button
    /// instead of answering. Removed once a window has been answered.
    private var denyHandlers: [String: () -> Void] = [:]

    func showApprovalWindow(
        id: String,
        request: ClientCredentialStore.Request,
        enabledServiceNames: [String],
        onApprove: @escaping (Bool) -> Void,
        onDeny: @escaping () -> Void
    ) {
        // Replace any stale window for the same key.
        closeWindow(for: id)

        // Create the SwiftUI view
        let approvalView = ConnectionApprovalView(
            request: request,
            enabledServiceNames: enabledServiceNames,
            onApprove: { [weak self] alwaysTrust in
                onApprove(alwaysTrust)
                self?.closeWindow(for: id)
            },
            onDeny: { [weak self] in
                onDeny()
                self?.closeWindow(for: id)
            }
        )

        let window = Self.makeWindow(for: approvalView)
        window.delegate = self

        // Initial centering
        window.center()

        // Store references
        let cascadeIndex = windows.count
        windows[id] = window
        denyHandlers[id] = onDeny

        // Leave keyboard focus with the current app until the person clicks the panel.
        window.orderFrontRegardless()
        notifyAboutPendingApproval()

        // Center again after showing to ensure proper positioning.
        // Offset each additional window so concurrent requests
        // do not hide each other.
        Task { @MainActor in
            if let screen = NSScreen.main {
                let screenRect = screen.visibleFrame
                let windowRect = window.frame
                let offset = CGFloat(cascadeIndex) * 24
                let x = (screenRect.width - windowRect.width) / 2 + screenRect.origin.x + offset
                let y = (screenRect.height - windowRect.height) / 2 + screenRect.origin.y - offset
                window.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
    }

    /// Makes the window for an approval dialog, which ``ScreenshotMode`` also captures.
    static func makeWindow(for approvalView: ConnectionApprovalView) -> NSWindow {
        let hostingController = NSHostingController(rootView: approvalView)

        // Size the window to fit the view, which grows with its notes.
        let window = ConnectionApprovalPanel(
            contentRect: NSRect(origin: .zero, size: hostingController.view.fittingSize),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.title = "Connection Request"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = false
        window.titlebarAppearsTransparent = false
        return window
    }

    /// Send one notification while requests are pending, only with prior permission.
    private func notifyAboutPendingApproval() {
        guard notificationID == nil else { return }
        let id = "connection-approval-\(UUID().uuidString)"
        notificationID = id
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .authorized,
                notificationID == id
            else { return }

            let content = UNMutableNotificationContent()
            content.title = "Connection Request"
            content.body = "An app wants to connect to iMCP."
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            do {
                try await center.add(request)
                // The last panel may have closed while the notification was being scheduled.
                if notificationID != id { removeNotification(id) }
            } catch {
                Logger.server.error("Failed to send approval notification: \(error.localizedDescription)")
            }
        }
    }

    private func removeNotification(_ id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    func closeWindow(for id: String) {
        denyHandlers.removeValue(forKey: id)
        windows[id]?.close()
    }

    /// Treat closing a window with the title bar button as a denial,
    /// so the waiting connection is released instead of hanging forever.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
            let id = windows.first(where: { $0.value === window })?.key
        else { return }

        windows.removeValue(forKey: id)
        window.delegate = nil
        denyHandlers.removeValue(forKey: id)?()
        if windows.isEmpty, let notificationID {
            removeNotification(notificationID)
            self.notificationID = nil
        }
    }
}

#if DEBUG
    #Preview("Verified tool") {
        ConnectionApprovalView(
            request: Fixtures.verifiedToolRequest,
            enabledServiceNames: ["Calendar", "Contacts", "Reminders"],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Verified app") {
        ConnectionApprovalView(
            request: Fixtures.verifiedAppRequest,
            enabledServiceNames: ["Calendar", "Contacts", "Reminders"],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Verified app, no organization") {
        ConnectionApprovalView(
            request: Fixtures.verifiedAppWithoutOrganizationRequest,
            enabledServiceNames: [],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Unverified") {
        ConnectionApprovalView(
            request: Fixtures.unverifiedRequest,
            enabledServiceNames: ["Calendar", "Contacts", "Reminders"],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Known credential") {
        ConnectionApprovalView(
            request: Fixtures.knownCredentialRequest,
            enabledServiceNames: ["Calendar"],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Command-line login") {
        ConnectionApprovalView(
            request: Fixtures.loginRequest,
            enabledServiceNames: ["Calendar", "Contacts"],
            onApprove: { _ in },
            onDeny: {}
        )
    }

    #Preview("Unknown credential") {
        ConnectionApprovalView(
            request: Fixtures.unknownCredentialRequest,
            enabledServiceNames: ["Calendar", "Contacts"],
            onApprove: { _ in },
            onDeny: {}
        )
    }
#endif
