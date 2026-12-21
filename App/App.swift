import OSLog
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

        Settings {
            SettingsView(
                model: serverController,
                isMenuBarExtraInserted: appDelegate.isMenuBarExtraInserted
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
    // System removal must not overwrite the user's saved preference.
    var isMenuBarExtraInserted =
        UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool ?? true

    func applicationDidFinishLaunching(_ notification: Notification) {
        // An unset preference defaults to showing the menu bar item.
        if UserDefaults.standard.object(forKey: "showMenuBarExtra") as? Bool == false {
            shouldOpenSettings = true
        }
    }

    /// Lets running tool calls finish before iMCP quits, whether the person quits it or an update restarts it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if RunningCalls.shared.startQuitting() { return .terminateNow }
        // Logging out, restarting, and shutting down give a reason, and shouldn't wait long.
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        Task { @MainActor in
            if await !RunningCalls.shared.finish(within: reason == nil ? .seconds(30) : .seconds(3)) {
                Logger.server.notice(
                    "Quitting with \(RunningCalls.shared.count, privacy: .public) tool call(s) still running"
                )
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
