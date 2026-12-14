import Sparkle
import SwiftUI

/// Starts iMCP.
///
/// In Debug builds, `--screenshots <directory>` runs ``ScreenshotMode`` instead.
/// The argument is checked here, before ``App`` exists,
/// because creating `App` creates the server controller, which starts the server, and the updater.
@main
enum Main {
    @MainActor static func main() {
        #if DEBUG
            if let options = ScreenshotMode.Options(arguments: CommandLine.arguments) {
                ScreenshotMode.run(options)
            }
        #endif
        App.main()
    }
}

struct App: SwiftUI.App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openSettings) private var openSettings
    @StateObject private var serverController = ServerController()
    @AppStorage("isEnabled") private var isEnabled = true
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    // `startingUpdater: true` makes this the sole owner of update checking
    // for the app's lifetime.
    // Without it (or without ever constructing an updater at all),
    // the SUFeedURL / SUPublicEDKey keys in Info.plist are inert
    // and installs never learn about newer releases,
    // no matter how long they run.
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    var body: some Scene {
        @Bindable var appDelegate = appDelegate

        // The binding lets removal hide the item without terminating the server.
        MenuBarExtra(
            "iMCP",
            image: #"MenuIcon-\#(isEnabled ? "On" : "Off")"#,
            isInserted: $appDelegate.isMenuBarExtraInserted
        ) {
            ContentView(
                serverManager: serverController,
                isEnabled: $isEnabled,
                updater: updaterController.updater
            )
        }
        .menuBarExtraStyle(.window)
        .onChange(of: showMenuBarExtra) { _, showMenuBarExtra in
            appDelegate.isMenuBarExtraInserted = showMenuBarExtra
        }
        .onChange(of: appDelegate.shouldOpenSettings, initial: true) { _, shouldOpenSettings in
            guard shouldOpenSettings else { return }
            appDelegate.shouldOpenSettings = false
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }

        .onChange(of: appDelegate.shouldCheckOnboarding, initial: true) { _, shouldCheck in
            guard shouldCheck else { return }
            appDelegate.shouldCheckOnboarding = false
            #if DEBUG
                if OnboardingSnapshot.runIfRequested(
                    serverController: serverController,
                    isEnabled: $isEnabled,
                    updater: updaterController.updater
                ) {
                    return
                }
            #endif
            let defaults = UserDefaults.standard
            let hasSeen = defaults.bool(forKey: OnboardingGate.seenDefaultsKey)
            let hasTrusted = !serverController.trustedClients.isEmpty
            let hasServiceBeyondDefaults = serverController.computedServiceConfigs.contains {
                $0.name != "Maps" && $0.name != "Utilities" && $0.binding.wrappedValue
            }
            if OnboardingGate.shouldOpenAutomatically(
                hasSeenOnboarding: hasSeen,
                hasTrustedClient: hasTrusted,
                hasServiceOnBeyondDefaults: hasServiceBeyondDefaults
            ) {
                OnboardingWindowController.shared.present(
                    serverController: serverController,
                    isEnabled: $isEnabled
                )
            }
        }

        Settings {
            SettingsView(
                model: serverController,
                isMenuBarExtraInserted: appDelegate.isMenuBarExtraInserted,
                openSetupAssistant: {
                    OnboardingWindowController.shared.present(
                        serverController: serverController,
                        isEnabled: $isEnabled,
                        mode: .finishSetup
                    )
                }
            )
        }

        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}

@Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    var shouldOpenSettings = false
    var shouldCheckOnboarding = false
    // System removal must not overwrite the user's saved preference.
    var isMenuBarExtraInserted =
        UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool ?? true

    func applicationDidFinishLaunching(_ notification: Notification) {
        shouldCheckOnboarding = true
        DockPresence.shared.start()
        // An unset preference defaults to showing the menu bar item.
        if UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool == false {
            shouldOpenSettings = true
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // iMCP Helper's Open iMCP button opens imcp://pair, which only opens the pairing window.
        guard urls.contains(where: HomeHelperPairing.isPairingURL) else { return }
        Task { await HomeService.shared.pairFromURL() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Reopening the app must work even when the menu bar item is absent.
        shouldOpenSettings = true
        return false
    }
}

/// Shows iMCP in the Dock, with its menu bar, while a Settings, Setup Assistant or other titled window is open,
/// and goes back to the menu bar alone when the last one closes.
///
/// The menu bar panel and alerts are not titled windows, so they never put the app in the Dock.
@MainActor
final class DockPresence {
    static let shared = DockPresence()

    private var observers: [any NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
        ]
        for name in names {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification ? note.object as? NSWindow : nil
                    MainActor.assumeIsolated { self?.update(excluding: closing) }
                }
            )
        }
    }

    /// Whether a window that people use is open. A minimized window still counts, so it stays reachable.
    private func hasAppWindow(excluding closing: NSWindow?) -> Bool {
        NSApp.windows.contains { window in
            window !== closing
                && window.styleMask.contains(.titled)
                && !(window is NSPanel)
                && (window.isVisible || window.isMiniaturized)
        }
    }

    private func update(excluding closing: NSWindow?) {
        let wantsDock = hasAppWindow(excluding: closing)
        let current = NSApp.activationPolicy()
        if wantsDock, current != .regular {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        } else if !wantsDock, current != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
