import AppKit
import SwiftUI

struct ConnectionApprovalView: View {
    let request: ClientCredentialStore.Request
    let enabledServiceNames: [String]
    let onApprove: (Bool) -> Void  // Bool parameter is for "always allow"
    let onDeny: () -> Void

    /// How long "Allow" stays off after the dialog appears.
    ///
    /// The dialog takes focus when it opens,
    /// so a click or a key press meant for another window could land on it.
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

            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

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

@MainActor
class ConnectionApprovalWindowController: NSObject, NSWindowDelegate {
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
                self?.denyHandlers.removeValue(forKey: id)
                onApprove(alwaysTrust)
                self?.closeWindow(for: id)
            },
            onDeny: { [weak self] in
                self?.denyHandlers.removeValue(forKey: id)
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

        // Activate the app first
        NSApp.activate(ignoringOtherApps: true)

        // Show the window
        window.makeKeyAndOrderFront(nil)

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
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: hostingController.view.fittingSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        window.title = "Connection Request"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.isMovableByWindowBackground = false
        window.titlebarAppearsTransparent = false
        return window
    }

    func closeWindow(for id: String) {
        guard let window = windows.removeValue(forKey: id) else { return }
        window.delegate = nil
        window.close()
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
    }
}

#Preview("Verified tool") {
    ConnectionApprovalView(
        request: .init(
            claimedName: "claude-code",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .verified(
                VerifiedClient(
                    signature: ClientSignature(
                        identifier: "com.anthropic.claude-code",
                        team: "Q6L2SF6YDW",
                        publisher: "Anthropic PBC"
                    ),
                    isApplication: false
                )
            )
        ),
        enabledServiceNames: ["Calendar", "Contacts", "Reminders"],
        onApprove: { _ in },
        onDeny: {}
    )
}

#Preview("Verified app, no organization") {
    ConnectionApprovalView(
        request: .init(
            claimedName: "Claude",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: true,
            verification: .verified(
                VerifiedClient(
                    signature: ClientSignature(identifier: "com.example.app", team: "ABCDE12345"),
                    isApplication: true
                )
            )
        ),
        enabledServiceNames: [],
        onApprove: { _ in },
        onDeny: {}
    )
}

#Preview("Unverified") {
    ConnectionApprovalView(
        request: .init(
            claimedName: "node-test",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .failed(.debuggable)
        ),
        enabledServiceNames: ["Calendar", "Contacts", "Reminders"],
        onApprove: { _ in },
        onDeny: {}
    )
}

#Preview("Known credential") {
    ConnectionApprovalView(
        request: .init(
            claimedName: "Claude",
            record: ClientRecord(id: "abc", name: "Claude Desktop", issuedAt: .now, isTrusted: false),
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .unidentified
        ),
        enabledServiceNames: ["Calendar"],
        onApprove: { _ in },
        onDeny: {}
    )
}

#Preview("Unknown credential") {
    ConnectionApprovalView(
        request: .init(
            claimedName: "Cursor",
            record: nil,
            hasUnrecognizedCredential: true,
            wasTrustedByName: true,
            verification: .unidentified
        ),
        enabledServiceNames: ["Calendar", "Contacts"],
        onApprove: { _ in },
        onDeny: {}
    )
}
