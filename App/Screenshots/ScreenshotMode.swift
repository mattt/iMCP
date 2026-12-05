#if DEBUG
    import AppKit
    import ImageIO
    import ScreenCaptureKit
    import SwiftUI
    import UniformTypeIdentifiers

    /// Opens the app's windows with ``Fixtures`` data and writes each one to a PNG file.
    ///
    /// `iMCP --screenshots <directory>` runs this mode instead of the app,
    /// and `Scripts/screenshots.sh` builds the app and runs it.
    /// `Main` checks the argument before it creates `App`,
    /// so this mode doesn't start the server, the socket, Bonjour, the helper, the signature service, or the updater.
    /// The windows read their settings from ``FixtureSettings``
    /// and from a defaults suite that holds only registered values.
    ///
    /// Each window is written in light and dark appearance, at 2x, without its shadow.
    /// The window server captures the window with ScreenCaptureKit,
    /// so the image has the glass sidebar and the other materials.
    /// That needs an unlocked screen and, if capturing the app's own windows fails,
    /// Screen Recording permission for the app that runs the command.
    /// `--draw-in-app` draws each window inside the app instead,
    /// which needs neither, but leaves out the materials and draws the window as inactive.
    @MainActor
    enum ScreenshotMode {
        struct Options {
            var directory: URL
            var drawsInApp: Bool

            /// Reads the options, or returns `nil` if the arguments don't ask for screenshots.
            init?(arguments: [String]) {
                guard let flag = arguments.firstIndex(of: "--screenshots") else { return nil }
                guard flag + 1 < arguments.count, !arguments[flag + 1].hasPrefix("-") else {
                    ScreenshotMode.exit(failing: "--screenshots needs a directory.")
                }
                directory = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
                drawsInApp = arguments.contains("--draw-in-app")
            }
        }

        /// A window to capture, and the name of its images without the appearance.
        struct Capture {
            let name: String
            /// Changes the window after it lays out, such as to scroll to what the image must show.
            var prepare: (@MainActor (NSWindow) -> Void)? = nil
            let makeWindow: @MainActor (FixtureSettings) -> NSWindow
        }

        /// The windows to capture.
        ///
        /// To add one, add a capture here with a name that says what it shows.
        static let captures: [Capture] = [
            // The menu bar panel as it opens for the first time.
            menu("menu-first-launch") { $0.id == String(describing: MapsService.self) },
            menu("menu-all-services") { _ in true },
            settings("settings-general", pane: .general, title: "General"),
            settings("settings-clients", pane: .clients, title: "Clients"),
            // A service with only tools that read.
            settings("settings-photos", service: PhotosService.self, title: "Photos"),
            // "Allow tools that make changes" is off.
            settings("settings-music", service: MusicService.self, title: "Music"),
            // "Allow tools that make changes" is on.
            settings("settings-shortcuts", service: ShortcutsService.self, title: "Shortcuts"),
            settings("settings-calendar", service: CalendarService.self, title: "Calendar"),
            settings("settings-files", service: FilesService.self, title: "Files"),
            approval("approval-verified-app", request: Fixtures.verifiedAppRequest),
            approval("approval-unverified-client", request: Fixtures.unverifiedRequest),
            Capture(name: "confirmation-send-message") { _ in
                OutboundConfirmationWindowController.makeWindow(
                    for: OutboundConfirmationView(
                        request: Fixtures.sendMessageRequest,
                        onApprove: {},
                        onDecline: {}
                    )
                )
            },
        ]

        /// How long a window gets to lay out and to finish its animations,
        /// and for the dialogs' Allow button to turn on.
        private static let settleTime: Duration = .seconds(1.5)

        /// How long a window gets to finish the changes of a capture's `prepare`.
        private static let prepareTime: Duration = .seconds(0.5)

        /// How long the whole run can take before it fails.
        private static let timeout: TimeInterval = 180

        static func run(_ options: Options) -> Never {
            // Keep AppKit from saving the windows' state.
            // A registered value stays in memory.
            UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])

            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                exit(failing: "The screenshots took longer than \(Int(timeout)) seconds.")
            }
            Task {
                let succeeded = await captureAll(options)
                Foundation.exit(succeeded ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            app.run()
            Foundation.exit(EXIT_FAILURE)
        }

        private static func captureAll(_ options: Options) async -> Bool {
            if !options.drawsInApp, isScreenLocked {
                printError(
                    "The screen is locked, so the window server can't capture windows. Unlock the screen and run again, or pass --draw-in-app for images without the materials."
                )
                return false
            }
            do {
                try FileManager.default.createDirectory(at: options.directory, withIntermediateDirectories: true)
            } catch {
                printError("Can't create \(options.directory.path): \(error.localizedDescription)")
                return false
            }

            let suiteName = "co.dododo.iMCP.screenshots.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else { return false }
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let model = FixtureSettings(defaults: defaults)

            var expected: [URL] = []
            for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                for capture in captures {
                    let url = options.directory.appending(path: "\(capture.name)-\(appearanceName).png")
                    expected.append(url)
                    do {
                        try await write(capture, model: model, drawsInApp: options.drawsInApp, to: url)
                    } catch {
                        printError("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }

            let missing = expected.filter { !FileManager.default.fileExists(atPath: $0.path) }
            for url in missing {
                printError("Missing \(url.lastPathComponent)")
            }
            return missing.isEmpty
        }

        private static func write(
            _ capture: Capture,
            model: FixtureSettings,
            drawsInApp: Bool,
            to url: URL
        ) async throws {
            let window = capture.makeWindow(model)
            defer { window.close() }

            // The same place on every run, inside the main screen.
            if let screen = NSScreen.main?.visibleFrame {
                window.setFrameTopLeftPoint(NSPoint(x: screen.minX + 80, y: screen.maxY - 80))
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: settleTime)
            if let prepare = capture.prepare {
                prepare(window)
                try await Task.sleep(for: prepareTime)
            }
            if !window.isKeyWindow {
                printWarning("\(url.lastPathComponent): The window isn't active, so its controls look inactive.")
            }

            let image =
                drawsInApp
                ? try drawInApp(window)
                : try await captureWithWindowServer(window)
            try writePNG(image, to: url)
            print("Wrote \(url.lastPathComponent) (\(image.width) × \(image.height))")
        }

        // MARK: - Windows

        private static func settings(
            _ name: String,
            service: any Service.Type,
            title: String
        ) -> Capture {
            settings(name, pane: .service(String(describing: service)), title: title)
        }

        /// The Settings window, which the app's `Settings` scene makes.
        ///
        /// A scene saves its window's frame in the app's preferences,
        /// so this mode hosts the same view in a window of its own,
        /// with the title that the scene takes from the pane.
        private static func settings(_ name: String, pane: SettingsPane, title: String) -> Capture {
            Capture(name: name, prepare: scrollSidebarToSelection) { model in
                model.defaults.register(defaults: ["settingsPane": pane.rawValue])
                let view = SettingsView(model: model, isMenuBarExtraInserted: true)
                    .defaultAppStorage(model.defaults)
                let controller = NSHostingController(rootView: view)
                controller.sceneBridgingOptions = [.toolbars]
                let window = NSWindow(contentViewController: controller)
                window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
                window.toolbarStyle = .unified
                window.title = title
                window.isReleasedWhenClosed = false
                return window
            }
        }

        /// Scrolls the Settings sidebar so that the selected pane shows,
        /// with the rows after it, when the pane is low in the list.
        private static func scrollSidebarToSelection(_ window: NSWindow) {
            guard let contentView = window.contentView,
                let sidebar = tableView(in: contentView, where: { $0.selectedRow >= 0 })
            else {
                printWarning("\(window.title): Can't find the sidebar's selected row.")
                return
            }
            sidebar.scrollRowToVisible(min(sidebar.selectedRow + 2, sidebar.numberOfRows - 1))
        }

        private static func tableView(in view: NSView, where predicate: (NSTableView) -> Bool) -> NSTableView? {
            if let tableView = view as? NSTableView, predicate(tableView) {
                return tableView
            }
            for subview in view.subviews {
                if let tableView = tableView(in: subview, where: predicate) {
                    return tableView
                }
            }
            return nil
        }

        /// The menu bar panel, which the app's `MenuBarExtra` scene shows under its menu bar icon,
        /// with the server on and the services for which `isOn` returns `true`.
        ///
        /// The scene's panel belongs to the status item,
        /// so this mode hosts the same view in a borderless panel of its own,
        /// with rounded corners and the size of the view.
        private static func menu(_ name: String, isOn: @escaping (ServiceConfig) -> Bool) -> Capture {
            Capture(name: name) { settings in
                // A model of its own, so that the other captures keep the services in `FixtureSettings`.
                let model = FixtureSettings(defaults: settings.defaults)
                for config in model.computedServiceConfigs {
                    model.setService(config, enabled: isOn(config))
                }
                let view = ContentView(model: model, isEnabled: .constant(true), updater: FixtureUpdater())
                let controller = NSHostingController(rootView: view)
                controller.sizingOptions = [.preferredContentSize]
                let panel = MenuPanel(contentViewController: controller)
                panel.styleMask = [.borderless, .nonactivatingPanel]
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.isReleasedWhenClosed = false
                controller.view.wantsLayer = true
                controller.view.layer?.cornerRadius = menuCornerRadius
                controller.view.layer?.cornerCurve = .continuous
                controller.view.layer?.masksToBounds = true
                return panel
            }
        }

        /// The corner radius of the menu bar panel, in points.
        private static let menuCornerRadius: CGFloat = 12

        private static func approval(_ name: String, request: ClientCredentialStore.Request) -> Capture {
            Capture(name: name) { model in
                ConnectionApprovalWindowController.makeWindow(
                    for: ConnectionApprovalView(
                        request: request,
                        enabledServiceNames: model.enabledServiceNames,
                        onApprove: { _ in },
                        onDeny: {}
                    )
                )
            }
        }

        // MARK: - Capturing

        /// Captures the window as the window server shows it, without its shadow.
        ///
        /// The app's own windows need no Screen Recording permission.
        /// If that capture fails and the app has the permission, this tries again with it.
        /// It never asks for the permission.
        private static func captureWithWindowServer(_ window: NSWindow) async throws -> CGImage {
            let windowID = CGWindowID(window.windowNumber)
            let configuration = SCStreamConfiguration()
            // 2x, whatever the screen's scale.
            configuration.width = Int(window.frame.width * 2)
            configuration.height = Int(window.frame.height * 2)
            configuration.captureResolution = .best
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            configuration.shouldBeOpaque = false
            configuration.backgroundColor = .clear

            func capture(from content: SCShareableContent) async throws -> CGImage {
                guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                    throw ScreenshotError("ScreenCaptureKit doesn't list the window.")
                }
                return try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: scWindow),
                    configuration: configuration
                )
            }

            do {
                return try await capture(from: SCShareableContent.currentProcess)
            } catch {
                guard CGPreflightScreenCaptureAccess() else {
                    throw ScreenshotError(
                        "ScreenCaptureKit couldn't capture the window (\(error.localizedDescription)). Give the app that runs this command Screen Recording permission in System Settings > Privacy & Security > Screen & System Audio Recording, or pass --draw-in-app for images without the materials."
                    )
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                return try await capture(from: content)
            }
        }

        /// Draws the window's frame view, with its title bar, into a 2x bitmap.
        ///
        /// The window server composites the glass sidebar and other materials,
        /// so they are missing, and the window draws as inactive.
        private static func drawInApp(_ window: NSWindow) throws -> CGImage {
            guard let frameView = window.contentView?.superview,
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(frameView.bounds.width * 2),
                    pixelsHigh: Int(frameView.bounds.height * 2),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .calibratedRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            else { throw ScreenshotError("Can't make a bitmap for the window.") }
            bitmap.size = frameView.bounds.size
            frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
            guard let image = bitmap.cgImage else { throw ScreenshotError("Can't draw the window.") }
            return image
        }

        /// Writes a 2x image, with a resolution of 144 pixels per inch so that apps show it at its size in points.
        private static func writePNG(_ image: CGImage, to url: URL) throws {
            let type = UTType.png.identifier as CFString
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
                throw ScreenshotError("Can't create \(url.lastPathComponent).")
            }
            let properties: [CFString: Any] = [
                kCGImagePropertyDPIWidth: 144,
                kCGImagePropertyDPIHeight: 144,
            ]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ScreenshotError("Can't write \(url.lastPathComponent).")
            }
        }

        // MARK: - Errors

        private static var isScreenLocked: Bool {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        }

        private static func printError(_ message: String) {
            FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        }

        private static func printWarning(_ message: String) {
            FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
        }

        fileprivate nonisolated static func exit(failing message: String) -> Never {
            FileHandle.standardError.write(Data("error: \(message)\n".utf8))
            Foundation.exit(EXIT_FAILURE)
        }
    }

    /// A borderless panel that can become key, as the `MenuBarExtra` panel does,
    /// so that its controls look active.
    private final class MenuPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private struct ScreenshotError: LocalizedError {
        let errorDescription: String?

        init(_ message: String) {
            errorDescription = message
        }
    }
#endif
