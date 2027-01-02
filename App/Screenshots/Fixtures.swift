#if DEBUG
    import AppKit
    import SwiftUI

    /// Invented data for previews and ``ScreenshotMode``.
    ///
    /// No name, address, or account here belongs to a real person.
    /// Addresses use `example.com`.
    enum Fixtures {
        // MARK: - Clients

        static let claudeCode = ClientSignature(
            identifier: "com.anthropic.claude-code",
            team: "Q6L2SF6YDW",
            publisher: "Anthropic PBC"
        )

        static let claudeApp = ClientSignature(
            identifier: "com.anthropic.claudefordesktop",
            team: "Q6L2SF6YDW",
            publisher: "Anthropic PBC"
        )

        /// A fixed day, so that the trusted clients show the same dates on every run.
        static func day(_ day: Int, of month: Int) -> Date {
            DateComponents(calendar: .init(identifier: .gregorian), year: 2026, month: month, day: day, hour: 12)
                .date!
        }

        // MARK: - Connection approval

        static let verifiedToolRequest = ClientCredentialStore.Request(
            claimedName: "claude-code",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .verified(VerifiedClient(signature: claudeCode, isApplication: false))
        )

        static let verifiedAppRequest = ClientCredentialStore.Request(
            claimedName: "Claude",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .verified(VerifiedClient(signature: claudeApp, isApplication: true))
        )

        static let verifiedAppWithoutOrganizationRequest = ClientCredentialStore.Request(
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
        )

        static let unverifiedRequest = ClientCredentialStore.Request(
            claimedName: "node-test",
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .failed(.debuggable)
        )

        static let knownCredentialRequest = ClientCredentialStore.Request(
            claimedName: "Claude",
            record: ClientRecord(id: "abc", name: "Claude Desktop", issuedAt: day(3, of: 11), isTrusted: false),
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            verification: .unidentified
        )

        static let unknownCredentialRequest = ClientCredentialStore.Request(
            claimedName: "Cursor",
            record: nil,
            hasUnrecognizedCredential: true,
            wasTrustedByName: true,
            verification: .unidentified
        )

        static let loginRequest = ClientCredentialStore.Request(
            claimedName: CommandLineClient.name,
            record: nil,
            hasUnrecognizedCredential: false,
            wasTrustedByName: false,
            loginCode: LoginCode("048213")
        )

        // MARK: - Outbound confirmation

        static let sendMessageRequest = OutboundConfirmationRequest(
            action: "Send Message",
            clientName: "Claude Desktop",
            details: [
                .init(label: "To", value: "+15551234567"),
                .init(label: "Service", value: "iMessage"),
            ],
            body: "Running ten minutes late. Save me a seat?"
        )
    }

    // MARK: - Settings

    /// Settings with invented services, clients, folders, and calendars.
    ///
    /// Changes stay in memory.
    /// The `@AppStorage` settings come from ``defaults``,
    /// which holds only registered values, so nothing is written to disk.
    @MainActor
    final class FixtureSettings: SettingsModel {
        let defaults: UserDefaults

        /// The services that are on, by the names of their `ServerController` settings without "Enabled".
        private var enabledServices: Set<String> = [
            "calendar", "contacts", "files", "maps", "music", "notes", "photos", "reminders", "shortcuts",
            "utilities", "weather",
        ]
        private var disabledTools: Set<String> = ["events_delete", "photos_contact_sheet"]

        private(set) var trustedClients: [ClientRecord] = [
            ClientRecord(
                id: ClientRecord.id(for: Fixtures.claudeCode),
                name: "claude-code",
                issuedAt: Fixtures.day(14, of: 10),
                isTrusted: true,
                signature: Fixtures.claudeCode
            ),
            ClientRecord(
                id: ClientRecord.id(for: Fixtures.claudeApp),
                name: "Claude",
                issuedAt: Fixtures.day(2, of: 9),
                isTrusted: true,
                signature: Fixtures.claudeApp
            ),
            ClientRecord(
                id: "5f2b8c1e9a7d4e6f8b3a0c2d1e4f6a8b",
                name: "Cursor",
                issuedAt: Fixtures.day(21, of: 11),
                isTrusted: true
            ),
        ]
        // In the order that `ClientCredentialStore.trustedRecords` gives.
        .sorted(byLocalizedName: \.displayName, tieBreaker: \.id)
        private(set) var legacyTrustedClientNames: [String] = []

        let serverCommand = "/Applications/iMCP.app/Contents/MacOS/imcp-server"
        private(set) var launchesAtLogin = true

        private var folders: [(id: UUID, status: FilesRootStatus)] = [
            (
                UUID(uuidString: "6F1C2A4E-0B3D-4E5F-8A9B-1C2D3E4F5A6B")!,
                FilesRootStatus(name: "Projects", path: "/Users/example/Projects", state: .available)
            ),
            (
                UUID(uuidString: "7A2D3B5F-1C4E-4F60-9BAC-2D3E4F5A6B7C")!,
                FilesRootStatus(name: "Recipes", path: "/Users/example/Documents/Recipes", state: .available)
            ),
            (
                UUID(uuidString: "8B3E4C60-2D5F-4071-ACBD-3E4F5A6B7C8D")!,
                FilesRootStatus(
                    name: "Trip Planning",
                    path: "/Users/example/Library/Mobile Documents/com~apple~CloudDocs/Trip Planning",
                    state: .available
                )
            ),
        ]

        private let accounts: [CalendarAccount] = [
            CalendarAccount(
                name: "Other",
                calendars: [
                    .init(
                        id: "fixture-birthdays",
                        title: "Birthdays",
                        color: .systemGray,
                        allowsContentModifications: false
                    ),
                    .init(id: "fixture-holidays", title: "US Holidays", color: .systemGreen),
                ]
            ),
            CalendarAccount(
                name: "iCloud",
                calendars: [
                    .init(id: "fixture-family", title: "Family", color: .systemOrange),
                    .init(id: "fixture-home", title: "Home", color: .systemBlue),
                    .init(id: "fixture-running", title: "Running Club", color: .systemYellow),
                    .init(id: "fixture-work", title: "Work", color: .systemPurple),
                ]
            ),
            CalendarAccount(
                name: "work@example.com",
                calendars: [
                    .init(id: "fixture-calendar", title: "Calendar", color: .systemCyan),
                    .init(id: "fixture-team", title: "Team Events", color: .systemRed),
                ]
            ),
        ]
        // In the order that `CalendarService.calendarsBySource()` gives.
        .sorted(byLocalizedName: \.name, tieBreaker: \.name)

        init(defaults: UserDefaults) {
            self.defaults = defaults
            let selection = CalendarSelection(deselected: ["fixture-running", "fixture-holidays"])
            defaults.register(defaults: [
                "showMenuBarExtra": true,
                CalendarSelectionStore.key: try! JSONEncoder().encode(selection),
                ServiceWrites.settingKey(forService: String(describing: CalendarService.self)): true,
                ServiceWrites.settingKey(forService: String(describing: FilesService.self)): false,
                ServiceWrites.settingKey(forService: String(describing: MusicService.self)): false,
                ServiceWrites.settingKey(forService: String(describing: ShortcutsService.self)): true,
            ])
        }

        /// The names of the services that are on, as the approval dialog lists them.
        var enabledServiceNames: [String] {
            ClientCredentialStore.Request.serviceNames(
                turnedOn: computedServiceConfigs.filter(\.binding.wrappedValue).map(\.name),
                includingUtilities: binding("utilities").wrappedValue
            )
        }

        var computedServiceConfigs: [ServiceConfig] {
            ServiceRegistry.configureServices(
                calendarEnabled: binding("calendar"),
                captureEnabled: binding("capture"),
                contactsEnabled: binding("contacts"),
                filesEnabled: binding("files"),
                homeEnabled: binding("home"),
                locationEnabled: binding("location"),
                mapsEnabled: binding("maps"),
                mailEnabled: binding("mail"),
                messagesEnabled: binding("messages"),
                musicEnabled: binding("music"),
                notesEnabled: binding("notes"),
                phoneEnabled: binding("phone"),
                photosEnabled: binding("photos"),
                remindersEnabled: binding("reminders"),
                shortcutsEnabled: binding("shortcuts"),
                utilitiesEnabled: binding("utilities"),
                voiceMemosEnabled: binding("voiceMemos"),
                voicemailEnabled: binding("voicemail"),
                weatherEnabled: binding("weather"),
                // As a Release build lists it.
                includesWeather: true
            )
        }

        private func binding(_ service: String) -> Binding<Bool> {
            Binding(
                get: { self.enabledServices.contains(service) },
                set: { isOn in
                    self.objectWillChange.send()
                    if isOn {
                        self.enabledServices.insert(service)
                    } else {
                        self.enabledServices.remove(service)
                    }
                }
            )
        }

        func setService(_ config: ServiceConfig, enabled: Bool) {
            config.binding.wrappedValue = enabled
        }

        func isToolEnabled(_ name: String) -> Bool {
            !disabledTools.contains(name)
        }

        func setTool(_ name: String, enabled: Bool) {
            objectWillChange.send()
            if enabled {
                disabledTools.remove(name)
            } else {
                disabledTools.insert(name)
            }
        }

        func toolListChanged() {}

        func removeTrustedClient(_ record: ClientRecord) {
            objectWillChange.send()
            trustedClients.removeAll { $0.id == record.id }
        }

        func removeLegacyTrustedClient(_ name: String) {
            objectWillChange.send()
            legacyTrustedClientNames.removeAll { $0 == name }
        }

        func resetTrustedClients() {
            objectWillChange.send()
            trustedClients = []
            legacyTrustedClientNames = []
        }

        func setLaunchesAtLogin(_ enabled: Bool) throws {
            launchesAtLogin = enabled
        }

        func sharedFolders() -> [(id: UUID, status: FilesRootStatus)] {
            folders
        }

        func shareFolder(_ url: URL) throws {
            folders.append((UUID(), FilesRootStatus(name: url.lastPathComponent, path: url.path, state: .available)))
        }

        func stopSharingFolder(_ id: UUID) {
            folders.removeAll { $0.id == id }
        }

        func calendarAccounts() -> [CalendarAccount] {
            accounts
        }

        var calendarSelectionStore: CalendarSelectionStore {
            CalendarSelectionStore(defaults: defaults)
        }

        var initiallyExpandedCalendarAccounts: Set<String> { ["Other", "work@example.com"] }
    }

    // MARK: - Menu

    extension FixtureSettings: MenuModel {
        /// No tool titles, because reading a service's tools creates the service.
        /// The screenshots don't show help tags.
        func toolSummary(for config: ServiceConfig) -> String { "" }

        func setEnabled(_ enabled: Bool) async {}

        func updateServiceBindings() async {}
    }

    /// An updater that can check for updates and never does.
    struct FixtureUpdater: UpdateChecker {
        var canCheckForUpdates: Bool { true }

        func checkForUpdates() {}
    }

    extension CalendarAccount.Calendar {
        fileprivate init(
            id: String,
            title: String,
            color: NSColor,
            allowsContentModifications: Bool = true
        ) {
            self.init(
                id: id,
                title: title,
                color: color.usingColorSpace(.sRGB)?.cgColor,
                allowsContentModifications: allowsContentModifications
            )
        }
    }
#endif
