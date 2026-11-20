import AppKit
import Foundation
import SwiftUI

/// Whether the setup window should open on its own at launch.
///
/// It opens automatically only at the first launch.
/// Once a person has seen it, by finishing, by choosing Not Now,
/// or by closing its window,
/// it never opens on its own again. "Set Up iMCP…" in the menu or Settings still opens it.
enum OnboardingGate {
    static let seenDefaultsKey = "hasSeenOnboarding"

    static func shouldOpenAutomatically(
        hasSeenOnboarding: Bool,
        hasTrustedClient: Bool,
        hasServiceOnBeyondDefaults: Bool
    ) -> Bool {
        !hasSeenOnboarding && !hasTrustedClient && !hasServiceOnBeyondDefaults
    }
}

/// Shows the setup window, and brings it to the front if it is already open.
///
/// The window has one size for every step, `OnboardingView.width` by `OnboardingView.height` points.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var model: OnboardingModel?

    convenience init() {
        self.init(window: nil)
    }

    /// Opens the setup window for `serverController` and `isEnabled` in `mode`.
    /// Without a mode, it is the introduction the first time; after that it resumes at the first step that is not done.
    /// If the window is already open, it starts over in that mode and comes to the front.
    func present(serverController: ServerController, isEnabled: Binding<Bool>, mode: OnboardingMode? = nil) {
        let hasSeen = UserDefaults.standard.bool(forKey: OnboardingGate.seenDefaultsKey)
        let mode = mode ?? (hasSeen ? .finishSetup : .firstRun)

        if let window, let model {
            model.reset(mode: mode)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let model = OnboardingModel(mode: mode, serverController: serverController, isEnabled: isEnabled)
        model.actions = OnboardingModel.Actions(
            close: { [weak self] in self?.close() },
            openSettings: {
                NSApp.activate(ignoringOtherApps: true)
                // Send the action that opens the app's Settings window to the first object in the responder chain
                // that handles it.
                // The `showSettingsWindow:` selector is not public API.
                // This closure runs in an AppKit window controller, outside any SwiftUI view,
                // so it can't use the `openSettings` environment action that `App.swift` and `ContentView.swift` use.
                // If a future macOS drops the selector, no object handles the action and `sendAction` returns `false`.
                // This code ignores that result and has no fallback,
                // so Open Settings then closes the setup window and opens nothing.
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        )
        show(model)
    }

    func show(_ model: OnboardingModel, initialStep: OnboardingStep? = nil, extra: ((AnyView) -> AnyView)? = nil) {
        self.model = model
        if let initialStep { model.jump(to: initialStep) }
        let window = Self.makeWindow(model: model, extra: extra)
        window.delegate = self
        self.window = window
        window.center()

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// A titled window with a transparent title bar around the setup view.
    static func makeWindow(model: OnboardingModel, extra: ((AnyView) -> AnyView)? = nil) -> NSWindow {
        var root = AnyView(OnboardingView(model: model))
        if let extra { root = extra(root) }
        let controller = NSHostingController(rootView: root)
        // The window keeps one size, so it doesn't follow the controller's preferred size.
        controller.sizingOptions = []
        let size = NSSize(width: OnboardingView.width, height: OnboardingView.height)
        controller.view.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.title = "Set Up iMCP"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // Opaque, so the title bar area shows the window's own background with its real rounded corners.
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // Closing is Not Now: the introduction does not open on its own again.
        UserDefaults.standard.set(true, forKey: OnboardingGate.seenDefaultsKey)
        model?.windowWillClose()
        model = nil
        window = nil
    }
}
