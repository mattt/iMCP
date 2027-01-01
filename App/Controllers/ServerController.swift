import AppKit
import MCP
import OSLog
import Ontology
import SwiftUI
import SystemPackage
import UserNotifications

import struct Foundation.Data
import struct Foundation.Date
import class Foundation.JSONDecoder
import class Foundation.JSONEncoder

private let log = Logger.server

struct ServiceConfig: Identifiable {
    let id: String
    let name: String
    /// What clients can do with the service, as Settings describes it.
    let summary: String
    let iconName: String
    let color: Color
    let binding: Binding<Bool>

    /// The service, created the first time that something uses it.
    ///
    /// Creating a service can start it, as `LocationService` does when it has access,
    /// so a list of services, such as the Settings sidebar, doesn't create them.
    var service: any Service { makeService() }
    private let makeService: () -> any Service

    var isActivated: Bool {
        get async {
            await service.isActivated
        }
    }

    init<S: Service>(
        name: String,
        summary: String,
        iconName: String,
        color: Color,
        service: @autoclosure @escaping () -> S,
        binding: Binding<Bool>
    ) {
        self.id = String(describing: S.self)
        self.name = name
        self.summary = summary
        self.iconName = iconName
        self.color = color
        self.makeService = service
        self.binding = binding
    }
}

enum ServiceRegistry {
    static let services: [any Service] = {
        var services: [any Service] = [
            CalendarService.shared,
            CaptureService.shared,
            ContactsService.shared,
            FilesService.shared,
            HomeService.shared,
            LocationService.shared,
            MapsService.shared,
            MailService.shared,
            MessageService.shared,
            MusicService.shared,
            NotesService.shared,
            PhoneService.shared,
            PhotosService.shared,
            RemindersService.shared,
            ShortcutsService.shared,
            UtilitiesService.shared,
            VoiceMemosService.shared,
        ]
        if VoicemailService.isSupported {
            services.append(VoicemailService.shared)
        }
        #if WEATHERKIT_AVAILABLE
            services.append(WeatherService.shared)
        #endif
        return services
    }()

    static func configureServices(
        calendarEnabled: Binding<Bool>,
        captureEnabled: Binding<Bool>,
        contactsEnabled: Binding<Bool>,
        filesEnabled: Binding<Bool>,
        homeEnabled: Binding<Bool>,
        locationEnabled: Binding<Bool>,
        mapsEnabled: Binding<Bool>,
        mailEnabled: Binding<Bool>,
        messagesEnabled: Binding<Bool>,
        musicEnabled: Binding<Bool>,
        notesEnabled: Binding<Bool>,
        phoneEnabled: Binding<Bool>,
        photosEnabled: Binding<Bool>,
        remindersEnabled: Binding<Bool>,
        shortcutsEnabled: Binding<Bool>,
        utilitiesEnabled: Binding<Bool>,
        voiceMemosEnabled: Binding<Bool>,
        voicemailEnabled: Binding<Bool>,
        weatherEnabled: Binding<Bool>
    ) -> [ServiceConfig] {
        var configs: [ServiceConfig] = [
            ServiceConfig(
                name: "Calendar",
                summary: "View, create, update, and delete calendar events.",
                iconName: "calendar",
                color: .red,
                service: CalendarService.shared,
                binding: calendarEnabled
            ),
            ServiceConfig(
                name: "Capture",
                summary: "Take pictures with the camera, record audio, and take screenshots.",
                iconName: "camera.on.rectangle.fill",
                color: .gray.mix(with: .black, by: 0.7),
                service: CaptureService.shared,
                binding: captureEnabled
            ),
            ServiceConfig(
                name: "Contacts",
                summary: "Look up your own contact card, and search, create, and update contacts.",
                iconName: "person.crop.square.filled.and.at.rectangle.fill",
                color: .brown,
                service: ContactsService.shared,
                binding: contactsEnabled
            ),
            ServiceConfig(
                name: "Files",
                summary: "Read and search the folders that you share, and, if you allow it, change files in them.",
                iconName: "folder.fill",
                color: .teal,
                service: FilesService.shared,
                binding: filesEnabled
            ),
            ServiceConfig(
                name: "Home",
                summary: "Control HomeKit accessories, scenes, and automations, and organize rooms and zones.",
                iconName: "house.fill",
                color: .orange,
                service: HomeService.shared,
                binding: homeEnabled
            ),
            ServiceConfig(
                name: "Location",
                summary: "Get your current location, and convert between addresses and coordinates.",
                iconName: "location.fill",
                color: .blue,
                service: LocationService.shared,
                binding: locationEnabled
            ),
            ServiceConfig(
                name: "Maps",
                summary: "Search for places, get directions and travel times, and generate map images.",
                iconName: "mappin.and.ellipse",
                color: .purple,
                service: MapsService.shared,
                binding: mapsEnabled
            ),
            ServiceConfig(
                name: "Mail",
                summary: "Search and read the mail stored on your Mac, and open new drafts in your email app.",
                iconName: "envelope.fill",
                color: .blue,
                service: MailService.shared,
                binding: mailEnabled
            ),
            ServiceConfig(
                name: "Messages",
                summary: "List your conversations, and read your message history, including attachments.",
                iconName: "message.fill",
                color: .green,
                service: MessageService.shared,
                binding: messagesEnabled
            ),
            ServiceConfig(
                name: "Music",
                summary:
                    "See what's playing in Music, control playback, read your playlists and library, search the Apple Music catalog, and add to your library.",
                iconName: "music.note",
                color: .black,
                service: MusicService.shared,
                binding: musicEnabled
            ),
            ServiceConfig(
                name: "Notes",
                summary: "Search notes by text, folder, or date, and read them as Markdown.",
                iconName: "note.text",
                color: .yellow,
                service: NotesService.shared,
                binding: notesEnabled
            ),
            ServiceConfig(
                name: "Phone",
                summary: "View the call history synced from your iPhone, and start calls with confirmation.",
                iconName: "phone.fill",
                color: .green,
                service: PhoneService.shared,
                binding: phoneEnabled
            ),
            ServiceConfig(
                name: "Photos",
                summary:
                    "Find photos and videos by album, date, type, or place, view them as images, and find the objects and text in them on this Mac.",
                iconName: "photo.on.rectangle",
                color: .pink,
                service: PhotosService.shared,
                binding: photosEnabled
            ),
            ServiceConfig(
                name: "Reminders",
                summary: "View, create, update, and delete reminders and reminder lists.",
                iconName: "list.bullet",
                color: .orange,
                service: RemindersService.shared,
                binding: remindersEnabled
            ),
            ServiceConfig(
                name: "Shortcuts",
                summary: "List and run the shortcuts on your Mac, with optional text input.",
                iconName: "square.2.layers.3d",
                color: .indigo,
                service: ShortcutsService.shared,
                binding: shortcutsEnabled
            ),
            ServiceConfig(
                name: "Voice Memos",
                summary: "Fetch recordings from Voice Memos, with their transcripts and audio.",
                iconName: "waveform",
                color: .red,
                service: VoiceMemosService.shared,
                binding: voiceMemosEnabled
            ),
        ]
        if VoicemailService.isSupported {
            configs.append(
                ServiceConfig(
                    name: "Voicemail",
                    summary: "Fetch the voicemails synced from your iPhone, with their transcripts and audio.",
                    iconName: "recordingtape",
                    color: .green,
                    service: VoicemailService.shared,
                    binding: voicemailEnabled
                )
            )
        }
        #if WEATHERKIT_AVAILABLE
            configs.append(
                ServiceConfig(
                    name: "Weather",
                    summary: "Get current weather and daily, hourly, and minute-by-minute forecasts.",
                    iconName: "cloud.sun.fill",
                    color: .cyan,
                    service: WeatherService.shared,
                    binding: weatherEnabled
                )
            )
        #endif
        return configs
    }
}

@MainActor
final class ServerController: ObservableObject {
    @Published var serverStatus: String = "Starting..."

    /// Connections waiting for a person's decision, keyed by
    /// ``ClientCredentialStore/Request/approvalKey(connectionID:)``:
    /// connections with the same credential or verified signature share a window,
    /// and each other connection gets its own.
    private var approvals = ApprovalQueue<ClientCredentialStore.Request, ApprovalWaiter>()
    private let approvalWindowController = ConnectionApprovalWindowController()

    private let networkManager = ServerNetworkManager()

    // MARK: - AppStorage for Service Enablement States
    @AppStorage("calendarEnabled") private var calendarEnabled = false
    @AppStorage("captureEnabled") private var captureEnabled = false
    @AppStorage("contactsEnabled") private var contactsEnabled = false
    @AppStorage(FilesService.enabledKey) private var filesEnabled = false
    @AppStorage("homeEnabled") private var homeEnabled = false
    @AppStorage("locationEnabled") private var locationEnabled = false
    @AppStorage("mapsEnabled") private var mapsEnabled = true  // Default enabled
    @AppStorage("mailEnabled") private var mailEnabled = false
    @AppStorage("messagesEnabled") private var messagesEnabled = false
    @AppStorage("musicEnabled") private var musicEnabled = false
    @AppStorage("notesEnabled") private var notesEnabled = false
    @AppStorage("phoneEnabled") private var phoneEnabled = false
    @AppStorage(PhotosService.enabledKey) private var photosEnabled = false
    @AppStorage("remindersEnabled") private var remindersEnabled = false
    @AppStorage("shortcutsEnabled") private var shortcutsEnabled = false
    @AppStorage("utilitiesEnabled") private var utilitiesEnabled = true  // Default enabled
    @AppStorage("voiceMemosEnabled") private var voiceMemosEnabled = false
    @AppStorage("voicemailEnabled") private var voicemailEnabled = false
    @AppStorage("weatherEnabled") private var weatherEnabled = false

    // MARK: - Client Credentials
    private let credentials = ClientCredentialStore(storage: KeychainClientRecordStorage())
    /// The open connections that each credential or trusted signature let in or was issued to,
    /// so that removing a trusted client closes them.
    private var credentialSessions = CredentialSessions()
    private var commandLineNotifications = CommandLineClient.Notifications()

    // MARK: - AppStorage for Disabled Tools
    @AppStorage("disabledTools") private var disabledToolsData = Data()
    private var disabledToolsGeneration = 0

    // MARK: - Computed Properties for Service Configurations and Bindings
    var computedServiceConfigs: [ServiceConfig] {
        ServiceRegistry.configureServices(
            calendarEnabled: $calendarEnabled,
            captureEnabled: $captureEnabled,
            contactsEnabled: $contactsEnabled,
            filesEnabled: $filesEnabled,
            homeEnabled: $homeEnabled,
            locationEnabled: $locationEnabled,
            mapsEnabled: $mapsEnabled,
            mailEnabled: $mailEnabled,
            messagesEnabled: $messagesEnabled,
            musicEnabled: $musicEnabled,
            notesEnabled: $notesEnabled,
            phoneEnabled: $phoneEnabled,
            photosEnabled: $photosEnabled,
            remindersEnabled: $remindersEnabled,
            shortcutsEnabled: $shortcutsEnabled,
            utilitiesEnabled: $utilitiesEnabled,
            voiceMemosEnabled: $voiceMemosEnabled,
            voicemailEnabled: $voicemailEnabled,
            weatherEnabled: $weatherEnabled
        )
    }

    private var currentServiceBindings: [String: Binding<Bool>] {
        var bindings = Dictionary(
            uniqueKeysWithValues: computedServiceConfigs.map {
                ($0.id, $0.binding)
            }
        )
        // Utilities has no toggle in the menu, so it has no config,
        // but its tools still need a binding to be listed and called.
        bindings[String(describing: UtilitiesService.self)] = $utilitiesEnabled
        return bindings
    }

    // MARK: - Trusted Clients Management

    /// The clients that connect without an approval dialog, sorted by name.
    var trustedClients: [ClientRecord] {
        credentials.trustedRecords
    }

    /// The names of clients that an earlier version trusted by name.
    /// They need approval again, because a name doesn't identify a client.
    var legacyTrustedClientNames: [String] {
        credentials.legacyTrustedNames
    }

    /// Revokes the credential or the trusted signature of a client and closes its connections.
    func removeTrustedClient(_ record: ClientRecord) {
        objectWillChange.send()
        let removal = credentials.remove(id: record.id, sessions: &credentialSessions)
        if let error = removal.error {
            log.error("Failed to remove trusted client: \(String(describing: error), privacy: .public)")
        }
        closeConnections(removal.connections)
    }

    func removeLegacyTrustedClient(_ name: String) {
        objectWillChange.send()
        credentials.removeLegacyTrustedName(name)
    }

    /// Revokes every credential and trusted signature, and closes the connections that used one.
    func resetTrustedClients() {
        objectWillChange.send()
        let removal = credentials.removeAll(sessions: &credentialSessions)
        if let error = removal.error {
            log.error("Failed to remove trusted clients: \(String(describing: error), privacy: .public)")
        }
        closeConnections(removal.connections)
    }

    /// Closes connections whose credential or trusted signature was removed.
    private func closeConnections(_ connectionIDs: Set<UUID>) {
        guard !connectionIDs.isEmpty else { return }
        log.notice("Closing \(connectionIDs.count) connection(s) whose trusted client was removed")
        Task {
            for id in connectionIDs {
                await networkManager.removeConnection(id)
            }
        }
    }

    // MARK: - Disabled Tools Management
    var disabledTools: Set<String> {
        get {
            (try? JSONDecoder().decode(Set<String>.self, from: disabledToolsData)) ?? []
        }
        set {
            objectWillChange.send()
            disabledToolsData = (try? JSONEncoder().encode(newValue)) ?? Data()
            disabledToolsGeneration += 1
            let generation = disabledToolsGeneration
            Task { await networkManager.updateDisabledTools(newValue, generation: generation) }
        }
    }

    func isToolEnabled(_ name: String) -> Bool {
        !disabledTools.contains(name)
    }

    func setTool(_ name: String, enabled: Bool) {
        var tools = disabledTools
        if enabled {
            tools.remove(name)
        } else {
            tools.insert(name)
        }
        disabledTools = tools
    }

    /// Tells clients to list the tools again after a service's "Allow tools that make changes" setting
    /// changed which of its tools it offers.
    func toolListChanged() {
        Task { await networkManager.updateServiceBindings(self.currentServiceBindings) }
    }

    func setService(_ config: ServiceConfig, enabled: Bool) {
        objectWillChange.send()
        config.binding.wrappedValue = enabled

        Task {
            if enabled, await !config.isActivated {
                do {
                    if config.service is HomeService {
                        if try await !HomeService.shared.activateAskingUser() {
                            self.objectWillChange.send()
                            config.binding.wrappedValue = false
                        }
                    } else {
                        try await config.service.activate()
                    }
                } catch {
                    self.objectWillChange.send()
                    config.binding.wrappedValue = false
                }
                // Settings stays behind other windows after a permission prompt closes,
                // so bring iMCP back to the front.
                NSApp.activate(ignoringOtherApps: true)
            }
            await networkManager.updateServiceBindings(self.currentServiceBindings)
        }
    }

    // MARK: - Connection Approval Methods

    /// Shows the dialog for a request in the approval queue.
    private func presentApproval(_ entry: ApprovalQueue<ClientCredentialStore.Request, ApprovalWaiter>.Entry) {
        let key = entry.key
        approvalWindowController.showApprovalWindow(
            id: key,
            request: entry.request,
            enabledServiceNames: ClientCredentialStore.Request.serviceNames(
                turnedOn: computedServiceConfigs.filter(\.binding.wrappedValue).map(\.name),
                includingUtilities: utilitiesEnabled
            ),
            onApprove: { alwaysTrust in
                self.finishApproval(key: key, approved: true, alwaysTrust: alwaysTrust)
            },
            onDeny: {
                self.finishApproval(key: key, approved: false, alwaysTrust: false)
            }
        )
    }

    /// Applies a person's decision to every connection waiting on the dialog for `key`.
    private func finishApproval(key: String, approved: Bool, alwaysTrust: Bool) {
        let resolution = approvals.resolve(key: key, approved: approved, now: .now)
        // The request expired or its connections closed while the dialog was open.
        guard let entry = resolution.removed.first else { return }
        let request = entry.request

        var newCredential: String?
        // A login issues its credential in its own waiter, and gives it to `imcp`, not to the person.
        if approved && alwaysTrust && !request.isLogin {
            objectWillChange.send()
            do {
                let trust = try credentials.alwaysTrust(request)
                newCredential = trust.credential
                // Removing the trusted client closes the connections that it was trusted for.
                for case let (connectionID as UUID, _) in entry.waiters {
                    credentialSessions.approve(connectionID, recordID: trust.record.id)
                }
            } catch {
                log.error("Failed to trust client: \(String(describing: error), privacy: .public)")
                showTrustError(error, clientName: request.displayName)
            }

            requestNotificationPermission()
        }

        log.notice(
            "\(approved ? "Approving" : "Denying") \(entry.waiters.count) connection(s) for client: \(request.displayName)"
        )
        for (_, waiter) in entry.waiters {
            approved ? waiter.approve(request.admission) : waiter.deny()
        }
        resolution.promoted.forEach(presentApproval)

        if let newCredential {
            Task { @MainActor in
                self.showNewCredential(newCredential, clientName: request.claimedName)
            }
        }
    }

    /// Asks for notification permission, to alert on future trusted connections.
    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [
            .alert, .sound, .badge,
        ]) { granted, error in
            if let error = error {
                log.error(
                    "Failed to request notification permissions: \(error.localizedDescription)"
                )
            } else {
                log.info("Notification permissions granted: \(granted)")
            }
        }
    }

    /// Denies requests that waited too long, and closes their dialogs.
    private func expireApprovals() {
        let resolution = approvals.expire(now: .now)
        for entry in resolution.removed {
            log.notice("Approval request for client \(entry.request.displayName) expired")
            approvalWindowController.closeWindow(for: entry.key)
            for (id, waiter) in entry.waiters {
                if let connectionID = id as? UUID, entry.request.isLogin {
                    expiredLogins.insert(connectionID)
                }
                waiter.deny()
            }
        }
        resolution.promoted.forEach(presentApproval)
    }

    // MARK: - Command-line client

    /// Logins whose dialogs expired, so that `imcp` learns that nobody answered.
    private var expiredLogins: Set<UUID> = []

    /// Asks the person to approve the command-line client, and issues it a trusted credential.
    ///
    /// - Parameters:
    ///   - connectionID: The connection that sent the login.
    ///   - sendCode: Sends the code that the dialog shows to `imcp`, and returns whether it could.
    ///   - isPeerWaiting: Whether `imcp` still waits for the answer.
    private func loginCommandLineClient(
        connectionID: UUID,
        sendCode: (LoginCode) -> Bool,
        isPeerWaiting: @escaping () -> Bool,
        finish: @escaping (CommandLineClient.LoginOutcome) -> Void
    ) {
        // `imcp` can quit before the request is in the queue, where closing the connection would find it.
        guard isPeerWaiting() else { return finish(.denied) }
        let code = LoginCode.generate()
        let request = credentials.loginRequest(code: code)
        log.notice("Login requested for client: \(request.claimedName)")
        let waiter = ApprovalWaiter(
            approve: { [weak self] _ in
                guard let self else { return finish(.failed) }
                guard isPeerWaiting() else { return finish(.denied) }
                self.objectWillChange.send()
                do {
                    finish(.approved(credential: try self.credentials.login().credential))
                    self.requestNotificationPermission()
                } catch {
                    log.error(
                        "Failed to log in the command-line client: \(String(describing: error), privacy: .public)"
                    )
                    finish(.failed)
                }
            },
            deny: { [weak self] in
                finish(self?.expiredLogins.remove(connectionID) != nil ? .expired : .denied)
            }
        )
        let admission = approvals.enqueue(
            key: request.approvalKey(connectionID: connectionID),
            cooldownKey: request.cooldownKey,
            request: request,
            id: connectionID,
            waiter: waiter,
            now: .now
        )
        if case .rejected = admission {
            log.notice("Refused a login: one was denied moments ago, or too many requests are waiting")
            return finish(.busy)
        }
        // The terminal gets the code before the dialog can show it, even if the dialog waits for others.
        guard sendCode(code) else { return cancelApproval(for: connectionID) }
        switch admission {
        case .show(let deadline):
            scheduleExpiry(at: deadline)
            if let entry = approvals.entries.last {
                presentApproval(entry)
            }
        case .queued(let deadline):
            scheduleExpiry(at: deadline)
        case .coalesced, .rejected:
            break
        }
    }

    /// Removes the earlier logins after `imcp` saved the credential of a new one.
    private func completeCommandLineLogin(credential: String) -> LocalSocketReply {
        guard let result = credentials.completeLogin(credential: credential, sessions: &credentialSessions) else {
            return LocalSocketReply(error: LocalSocketReply.failed)
        }
        objectWillChange.send()
        closeConnections(result.removal.connections)
        if let error = result.removal.error {
            log.error("Failed to remove an earlier login: \(String(describing: error), privacy: .public)")
            // The new login works, but the earlier one can too.
            return LocalSocketReply(error: LocalSocketReply.failed, revoked: false, saved: true)
        }
        return LocalSocketReply(revoked: result.removedEarlier, saved: true)
    }

    /// Removes the record for the credential that a logout presented.
    private func logoutCommandLineClient(credential: String?) -> LocalSocketReply {
        guard let removal = credentials.logout(credential: credential, sessions: &credentialSessions) else {
            return CommandLineClient.logoutReply(revoked: false, error: nil)
        }
        objectWillChange.send()
        closeConnections(removal.connections)
        if let error = removal.error {
            log.error("Failed to log out the command-line client: \(String(describing: error), privacy: .public)")
        }
        return CommandLineClient.logoutReply(revoked: true, error: removal.error)
    }

    /// Records that a trusted client connected or ran a tool.
    private func recordTrustedClientUse(id: String) {
        if credentials.recordUse(id: id) {
            objectWillChange.send()
        }
    }

    /// Records activity for the trusted client behind a connection, if any.
    private func recordTrustedClientUse(for connectionID: UUID) {
        guard let recordID = credentialSessions.approvedRecordID(for: connectionID) else { return }
        recordTrustedClientUse(id: recordID)
    }

    /// Releases what the app holds for a connection that closed.
    private func connectionClosed(_ connectionID: UUID) {
        credentialSessions.remove(connectionID)
        cancelApproval(for: connectionID)
        PhotosService.removeReferenceFiles(for: connectionID)
    }

    /// Stops waiting for a decision on a connection that closed.
    func cancelApproval(for connectionID: UUID) {
        let (waiter, resolution) = approvals.cancel(id: connectionID)
        waiter?.deny()
        for entry in resolution.removed {
            approvalWindowController.closeWindow(for: entry.key)
        }
        resolution.promoted.forEach(presentApproval)
    }

    private func scheduleExpiry(at deadline: ContinuousClock.Instant) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            self?.expireApprovals()
        }
    }

    init() {
        // No client can still read the image files that an earlier launch wrote.
        PhotosService.removeAllReferenceFiles()

        Task { [self] in
            // Initialize bindings from AppStorage before the server starts.
            // The menu sends the enabled state only when its content first appears,
            // so read the stored value here, before the socket accepts connections.
            await networkManager.setEnabled(UserDefaults.standard.object(forKey: "isEnabled") as? Bool ?? true)
            await networkManager.updateServiceBindings(self.currentServiceBindings)
            await networkManager.updateDisabledTools(self.disabledTools, generation: 0)

            // Register the approval handler before listening on the socket.
            // Otherwise the first connection after launch is rejected
            // immediately because the handler is still nil.
            await networkManager.setConnectionClosedHandler { [weak self] connectionID in
                await self?.connectionClosed(connectionID)
            }
            await networkManager.setConnectionUsedHandler { [weak self] connectionID in
                await self?.recordTrustedClientUse(for: connectionID)
            }
            await networkManager.setCommandLineClientHandlers(
                login: { [weak self] connectionID, sendCode, isPeerWaiting in
                    guard let self else { return .failed }
                    return await withCheckedContinuation { continuation in
                        let resumeGate = ResumeGate()
                        Task { @MainActor in
                            self.loginCommandLineClient(
                                connectionID: connectionID,
                                sendCode: sendCode,
                                isPeerWaiting: isPeerWaiting
                            ) { outcome in
                                Task {
                                    guard await resumeGate.shouldResume() else { return }
                                    continuation.resume(returning: outcome)
                                }
                            }
                        }
                    }
                },
                completeLogin: { [weak self] credential in
                    await self?.completeCommandLineLogin(credential: credential)
                        ?? LocalSocketReply(error: LocalSocketReply.failed)
                },
                logout: { [weak self] credential in
                    await self?.logoutCommandLineClient(credential: credential)
                        ?? LocalSocketReply(error: LocalSocketReply.failed)
                }
            )
            await networkManager.setConnectionApprovalHandler {
                [weak self] connectionID, clientInfo, credential, verification, prompts in
                guard let self = self else {
                    return nil
                }

                log.debug("ServerManager: Approval handler called for client \(clientInfo.name)")

                // Bridge approval UI actions back into the async handler.
                return await withCheckedContinuation { continuation in
                    let resumeGate = ResumeGate()
                    let resumeOnce: (ClientAdmission?) async -> Void = { value in
                        guard await resumeGate.shouldResume() else { return }
                        continuation.resume(returning: value)
                    }

                    Task { @MainActor in
                        self.showConnectionApprovalAlert(
                            connectionID: connectionID,
                            clientName: clientInfo.name,
                            credential: credential,
                            verification: verification,
                            prompts: prompts,
                            approve: { admission in
                                Task { await resumeOnce(admission) }
                            },
                            deny: {
                                Task { await resumeOnce(nil) }
                            }
                        )
                    }
                }
            }

            await self.networkManager.start()
            self.updateServerStatus("Running")
        }
    }

    /// Sends every service's binding to the server, including Utilities, which has no toggle.
    /// Called by the UI when service toggles change.
    func updateServiceBindings() async {
        await networkManager.updateServiceBindings(currentServiceBindings)
    }

    func startServer() async {
        await networkManager.start()
        updateServerStatus("Running")
    }

    func stopServer() async {
        await networkManager.stop()
        updateServerStatus("Stopped")
    }

    func setEnabled(_ enabled: Bool) async {
        await networkManager.setEnabled(enabled)
        updateServerStatus(enabled ? "Running" : "Disabled")
    }

    private func updateServerStatus(_ status: String) {
        log.info("Server status updated: \(status)")
        self.serverStatus = status
    }

    private func sendClientConnectionNotification(clientName: String) {
        let content = UNMutableNotificationContent()
        content.title = "Client Connected"
        content.body = "“\(clientName)” connected to iMCP."
        content.threadIdentifier = "client-connection-\(clientName)"

        let request = UNNotificationRequest(
            identifier: "client-connection-\(clientName)-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                log.error("Failed to send notification: \(error.localizedDescription)")
            } else {
                log.info("Sent notification for client connection: \(clientName)")
            }
        }
    }

    private func showConnectionApprovalAlert(
        connectionID: UUID,
        clientName: String,
        credential: String?,
        verification: ClientVerification,
        prompts: Bool,
        approve: @escaping (ClientAdmission) -> Void,
        deny: @escaping () -> Void
    ) {
        log.notice("Connection approval requested for client: \(clientName)")

        // A connection that turns the dialog off gets in only with a trusted credential.
        guard prompts else {
            guard let record = credentials.recordWithoutPrompt(credential: credential) else {
                log.notice("Denied client \(clientName): it has no trusted credential and asked for no dialog")
                deny()
                return
            }
            credentialSessions.approve(connectionID, recordID: record.id)
            recordTrustedClientUse(id: record.id)
            approve(record.admission)
            // Only `imcp` turns the dialog off.
            if commandLineNotifications.connect(recordID: record.id) {
                sendClientConnectionNotification(clientName: record.displayName)
            }
            return
        }

        // Only a trusted credential or signature skips the dialog; the reported name never does.
        let request: ClientCredentialStore.Request
        switch credentials.evaluate(credential: credential, verification: verification, claimedName: clientName) {
        case .approve(let record):
            log.notice(
                "Client \(record.displayName) presented a trusted \(record.signature == nil ? "credential" : "signature"), auto-approving"
            )
            credentialSessions.approve(connectionID, recordID: record.id)
            recordTrustedClientUse(id: record.id)
            approve(record.admission)

            // Notify the user on auto-approved connections.
            sendClientConnectionNotification(clientName: record.displayName)

            return
        case .ask(let pendingRequest):
            request = pendingRequest
            // Revoking the credential also closes a connection that waits for approval.
            if let record = pendingRequest.record {
                credentialSessions.add(connectionID, credentialID: record.id)
            }
        }

        if request.hasUnrecognizedCredential {
            log.notice("Client \(clientName) presented a credential that iMCP didn't issue or revoked")
        }

        // Coalesce concurrent approvals for the same credential or signature,
        // and bound the dialogs that clients can open.
        let admission = approvals.enqueue(
            key: request.approvalKey(connectionID: connectionID),
            cooldownKey: request.cooldownKey,
            request: request,
            id: connectionID,
            waiter: ApprovalWaiter(approve: approve, deny: deny),
            now: .now
        )
        switch admission {
        case .show(let deadline):
            scheduleExpiry(at: deadline)
            if let entry = approvals.entries.last {
                presentApproval(entry)
            }
        case .queued(let deadline):
            log.info("Queued approval for client \(clientName) until another dialog closes")
            scheduleExpiry(at: deadline)
        case .coalesced:
            log.info("Added connection to the open approval for client: \(clientName)")
        case .rejected(.coolingDown):
            log.notice("Denied client \(clientName): a request from it was denied moments ago")
            deny()
        case .rejected(.tooManyWaiting):
            log.notice("Denied client \(clientName): too many connections are waiting for approval")
            deny()
        }
    }

    /// Shows a credential that iMCP just issued, so that the person can add it to the client.
    /// iMCP stores only the credential's hash, so this is the only time it can be shown.
    private func showNewCredential(_ credential: String, clientName: String) {
        let alert = NSAlert()
        alert.messageText = "Add a Credential to \(clientName)"
        alert.informativeText = """
            To connect without approval next time, \
            add this environment variable to the iMCP server in the client's MCP settings. \
            iMCP doesn't keep a copy of the value.
            """

        let field = NSTextField(
            wrappingLabelWithString: "\(ClientCredential.environmentVariable)=\(credential)"
        )
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.preferredMaxLayoutWidth = 300
        field.frame.size = field.fittingSize
        alert.accessoryView = field

        alert.addButton(withTitle: "Copy Value")
        alert.addButton(withTitle: "Done")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            // Keep the credential off other devices and out of clipboard history.
            let pasteboard = NSPasteboard.general
            pasteboard.prepareForNewContents(with: .currentHostOnly)
            pasteboard.setString(credential, forType: .string)
            pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        }
    }

    private func showTrustError(_ error: any Swift.Error, clientName: String) {
        let alert = NSAlert()
        alert.messageText = "iMCP Couldn't Trust \(clientName)"
        alert.informativeText = """
            The connection is allowed this time, \
            but iMCP couldn't save its trust in the client's signature or credential: \(error)
            """
        alert.alertStyle = .warning
        Task { @MainActor in
            alert.runModal()
        }
    }
}

/// The callbacks that resume a connection waiting for approval.
private struct ApprovalWaiter {
    let approve: (ClientAdmission) -> Void
    let deny: () -> Void
}

// MARK: - Connection Management Components

// Manages a single MCP connection.
actor MCPConnectionManager {
    private let connectionID: UUID
    private let server: MCP.Server
    private let transport: SocketTransport
    private let parentManager: ServerNetworkManager
    private let approvalGate = ConnectionApprovalGate()
    private let toolCalls: ConnectionToolCalls
    private var isStopping = false

    /// How long a denied connection stays open for the error response to `initialize`.
    static let denialResponseTimeout: Duration = .seconds(1)

    /// Creates a manager for a socket whose client passed the code-signing check.
    /// The manager owns `descriptor` and closes it when it stops.
    init(connectionID: UUID, descriptor: Int32, parentManager: ServerNetworkManager) {
        self.connectionID = connectionID
        self.parentManager = parentManager
        let toolCalls = ConnectionToolCalls()
        self.toolCalls = toolCalls
        self.transport = SocketTransport(descriptor: descriptor, onEnd: { toolCalls.close() })

        // MCP server instance for this connection.
        // Some clients, such as ChatGPT,
        // describe the server to the model with only the first line of the instructions,
        // so keep them on one line.
        self.server = MCP.Server(
            name: Bundle.main.name ?? "iMCP",
            version: Bundle.main.serverVersion,
            instructions: """
                Use iMCP for apps and data on the user's Mac: \
                Calendar, Contacts, Location, Mail, Maps, Messages, Music, Notes, Phone, Photos, Reminders, Shortcuts, Voice Memos, Voicemail, Weather, \
                and the camera, microphone, and screen. \
                Only the services that the user turns on in iMCP have tools.
                """,
            capabilities: MCP.Server.Capabilities(
                resources: .init(),
                tools: .init(listChanged: true)
            )
        )
    }

    /// Starts the server and asks `approvalHandler` to approve the client's `initialize` request.
    /// The handler returns how iMCP admitted the connection, or `nil` to deny it.
    func start(approvalHandler: @escaping (MCP.Client.Info) async -> ClientAdmission?) async throws {
        do {
            log.notice("Starting MCP server for connection: \(self.connectionID)")
            // Register handlers only after the user approves the connection.
            // The handlers get the client from the approval,
            // which uses the names in `initialize` only for a client that nothing else identifies.
            try await server.start(
                transport: transport,
                gate: approvalGate,
                admit: { [weak self] clientInfo -> ToolCallClient? in
                    guard let self = self else { return nil }

                    log.info("Received initialize request from client: \(clientInfo.name)")

                    // Request user approval for the connection.
                    let admission = await approvalHandler(clientInfo)
                    log.info(
                        "Approval result for connection \(self.connectionID): \(admission != nil ? "Approved" : "Denied")"
                    )

                    guard let admission else {
                        // The client passed the signature check,
                        // so it gets the error response to `initialize` and then end of file,
                        // which tells it that iMCP is running and didn't approve it.
                        await self.transport.disconnectAfterDenial()
                        let (parentManager, connectionID) = (self.parentManager, self.connectionID)
                        Task {
                            // Close the connection even if the response is never sent.
                            try? await Task.sleep(for: MCPConnectionManager.denialResponseTimeout)
                            await parentManager.removeConnection(connectionID)
                        }
                        return nil
                    }
                    return admission.toolCallClient(for: clientInfo)
                },
                registerHandlers: { [weak self] client in
                    await self?.registerHandlers(client: client)
                }
            )

            log.notice("MCP Server started successfully for connection: \(self.connectionID)")

            // The SDK ends the message loop when the client disconnects,
            // but leaves the socket open. Close it.
            Task { [weak self] in
                guard let self else { return }
                await self.server.waitUntilCompleted()
                await self.parentManager.removeConnection(self.connectionID)
            }
        } catch {
            log.error("Failed to start MCP server: \(error.localizedDescription)")
            throw error
        }
    }

    private func registerHandlers(client: ToolCallClient) async {
        await parentManager.registerHandlers(
            for: server,
            connectionID: connectionID,
            client: client,
            gate: approvalGate,
            calls: toolCalls
        )
    }

    /// Tells the client that the tool list changed, if the connection is approved.
    func notifyToolListChanged() async {
        do {
            let sent = try await server.notify(ToolListChangedNotification.message(), ifApprovedBy: approvalGate)
            if sent {
                log.info("Notified client that tool list changed for connection: \(self.connectionID)")
            }
        } catch {
            log.error("Failed to notify client of tool list change: \(error)")

            // Clean up if the socket is closed.
            if let mcpError = error as? MCPError, case .transportError = mcpError {
                log.debug("Connection appears to be closed")
                await parentManager.removeConnection(connectionID)
            }
        }
    }

    func stop() async {
        // App shutdown and message-loop completion can both stop this connection.
        guard !isStopping else { return }
        isStopping = true
        // The SDK doesn't cancel the handlers that run when the server stops.
        toolCalls.close()
        await server.stop()
        // The server disconnects only a transport that it started.
        await transport.disconnect()
    }
}

/// Listens for `imcp-server` connections on the app's Unix domain socket.
final class LocalSocketListener: @unchecked Sendable {
    let path: String
    private let source: DispatchSourceRead
    /// The socket file that this listener bound.
    let fileStatus: LocalSocket.PathStatus

    /// Binds the socket at `path` and calls `onConnection` with each accepted descriptor.
    ///
    /// - Throws: ``LocalSocket/Error/addressInUse(_:)`` if another copy of iMCP listens at `path`.
    init(path: String, onConnection: @escaping @Sendable (Int32) -> Void) throws {
        let descriptor = try LocalSocket.listen(at: path) { occupant in
            LocalSocket.isOtherServer(occupant, requirement: CodeRequirement.server)
        }
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        self.path = path
        self.fileStatus = LocalSocket.status(at: path)

        let source = DispatchSource.makeReadSource(
            fileDescriptor: descriptor,
            queue: DispatchQueue(label: "me.mattt.iMCP.socket-listener")
        )
        source.setEventHandler {
            while true {
                do {
                    onConnection(try LocalSocket.accept(descriptor))
                } catch {
                    if (error as? LocalSocket.Error)?.code != EAGAIN {
                        log.error("Failed to accept a connection: \(String(describing: error), privacy: .public)")
                    }
                    break
                }
            }
        }
        source.setCancelHandler {
            close(descriptor)
        }
        self.source = source
        source.resume()

        log.info("Listening at \(path, privacy: .public)")
    }

    /// Whether the socket file that this listener bound is still at its path.
    var isAtPath: Bool {
        LocalSocket.status(at: path) == fileStatus
    }

    /// Stops listening and removes the socket file if no other listener replaced it.
    func cancel() {
        source.cancel()
        if isAtPath {
            unlink(path)
        }
        log.info("Stopped listening at \(self.path, privacy: .public)")
    }

    deinit {
        if !source.isCancelled {
            cancel()
        }
    }
}

actor ServerNetworkManager {
    private var isRunningState: Bool = false
    private var isEnabledState: Bool = true
    private var listener: LocalSocketListener?
    private var listenerRetryTask: Task<Void, Never>?
    /// The last reason that listening failed, so that each reason is reported once.
    private var listenerFailure: String?
    private var connections: [UUID: MCPConnectionManager] = [:]
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]
    /// Timers that close connections that aren't approved in time, keyed by connection.
    /// The handshake gets ``setupTimeout``.
    /// While the person decides on the approval dialog,
    /// the connection gets ``approvalTimeout`` instead,
    /// so deliberation doesn't count as a stalled handshake (#193)
    /// but an unanswered dialog doesn't hold the connection open forever.
    private var setupTimeoutTasks: [UUID: Task<Void, Never>] = [:]
    /// Connections that are accepted but not yet approved.
    private var unapprovedConnections: Set<UUID> = []
    /// Connections that wait for the approval handler.
    private var awaitingApproval: Set<UUID> = []
    private var removedConnections: Set<UUID> = []

    /// How long a connection has to send its hello and initialize request.
    static let setupTimeout: Duration = .seconds(10)
    /// How long a connection can wait for the person to decide.
    /// The approval dialog expires first; this is a backstop.
    static let approvalTimeout: Duration = ApprovalPolicy.default.expiry + .seconds(5)

    /// Decides whether to approve a connection,
    /// given the client's reported info, the credential it presented, if any,
    /// and what iMCP verified about its code signature.
    /// The handler returns how iMCP admitted the connection, or `nil` to deny it.
    /// The last argument is whether the app can ask the person.
    typealias ConnectionApprovalHandler =
        @Sendable (UUID, MCP.Client.Info, String?, ClientVerification, Bool) async -> ClientAdmission?
    private var connectionApprovalHandler: ConnectionApprovalHandler?

    /// Asks the person to approve the command-line client for a connection that sent a login.
    /// The second argument tells whether `imcp` still waits for the answer.
    typealias LoginHandler =
        @Sendable (
            UUID,
            _ sendCode: @escaping @Sendable (LoginCode) -> Bool,
            _ isPeerWaiting: @escaping @Sendable () -> Bool
        ) async -> CommandLineClient.LoginOutcome
    private var loginHandler: LoginHandler?

    /// Removes earlier logins after `imcp` saved the credential of a new one.
    typealias CompleteLoginHandler = @Sendable (String) async -> LocalSocketReply
    private var completeLoginHandler: CompleteLoginHandler?
    /// The connection whose login is open. There is one at a time.
    private var loginConnection: UUID?

    /// Removes the record for the credential that a logout presented.
    typealias LogoutHandler = @Sendable (String?) async -> LocalSocketReply
    private var logoutHandler: LogoutHandler?

    /// Called when a connection closes,
    /// so that its approval dialog and its record of the credential it used are released.
    typealias ConnectionClosedHandler = @Sendable (UUID) async -> Void
    private var connectionClosedHandler: ConnectionClosedHandler?

    /// Called when a connection invokes a tool, to update the client's last-used time.
    typealias ConnectionUsedHandler = @Sendable (UUID) async -> Void
    private var connectionUsedHandler: ConnectionUsedHandler?

    private let services = ServiceRegistry.services
    private var serviceBindings: [String: Binding<Bool>] = [:]
    private var disabledTools: Set<String> = []
    private var disabledToolsLastGeneration = -1

    func isRunning() -> Bool {
        isRunningState
    }

    func setConnectionClosedHandler(_ handler: @escaping ConnectionClosedHandler) {
        self.connectionClosedHandler = handler
    }

    func setConnectionUsedHandler(_ handler: @escaping ConnectionUsedHandler) {
        self.connectionUsedHandler = handler
    }

    func setCommandLineClientHandlers(
        login: @escaping LoginHandler,
        completeLogin: @escaping CompleteLoginHandler,
        logout: @escaping LogoutHandler
    ) {
        loginHandler = login
        completeLoginHandler = completeLogin
        logoutHandler = logout
    }

    func setConnectionApprovalHandler(_ handler: @escaping ConnectionApprovalHandler) {
        log.debug("Setting connection approval handler")
        self.connectionApprovalHandler = handler
    }

    func start() async {
        log.info("Starting network manager")
        isRunningState = true

        // Keep trying while another copy of iMCP holds the socket,
        // and listen again if the socket file is removed or replaced.
        listenerRetryTask?.cancel()
        listenerRetryTask = Task {
            while !Task.isCancelled, self.isRunningState {
                self.checkListener()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Listens if the app doesn't, or if its socket file is no longer at its path.
    ///
    /// Clients connect by path, so a listener whose file was removed or replaced
    /// gets no connections. Listening again replaces a file that another process put there,
    /// unless a copy of iMCP listens on it.
    private func checkListener() {
        if let listener {
            guard !listener.isAtPath else { return }
            log.notice(
                "The socket file at \(listener.path, privacy: .public) was removed or replaced. Listening again."
            )
            listener.cancel()
            self.listener = nil
        }
        startListening()
    }

    private func startListening() {
        let path = LocalSocket.serverPath(isSandboxed: LocalSocket.isSandboxed)
        do {
            listener = try LocalSocketListener(path: path) { [weak self] descriptor in
                guard let self else {
                    close(descriptor)
                    return
                }
                Task {
                    await self.handleNewConnection(descriptor)
                }
            }
            listenerFailure = nil
        } catch {
            // Report each reason once, not on every retry.
            let failure = String(describing: error)
            guard failure != listenerFailure else { return }
            listenerFailure = failure
            if case .notASocket = error as? LocalSocket.Error {
                log.fault(
                    "Clients can't connect: a file that isn't a socket is at \(path, privacy: .public). iMCP listens there again after the file is removed."
                )
            } else {
                log.error("Failed to listen at \(path, privacy: .public): \(failure, privacy: .public)")
            }
        }
    }

    func stop() async {
        log.info("Stopping network manager")
        isRunningState = false

        for (id, connectionManager) in connections {
            log.debug("Stopping connection: \(id)")
            await connectionManager.stop()
            connectionTasks[id]?.cancel()
        }

        for id in awaitingApproval.union(connections.keys) {
            await connectionClosedHandler?(id)
        }
        for task in setupTimeoutTasks.values {
            task.cancel()
        }

        connections.removeAll()
        connectionTasks.removeAll()
        setupTimeoutTasks.removeAll()
        unapprovedConnections.removeAll()
        awaitingApproval.removeAll()
        removedConnections.removeAll()

        listenerRetryTask?.cancel()
        listenerRetryTask = nil
        listener?.cancel()
        listener = nil
        listenerFailure = nil
    }

    func removeConnection(_ id: UUID) async {
        // Guard against redundant removal — calling stop() on an already-stopped
        // connection can trigger a double-resume in the SDK's transport continuation.
        guard !removedConnections.contains(id) else {
            log.debug("Connection \(id) already removed, skipping")
            return
        }
        removedConnections.insert(id)

        log.debug("Removing connection: \(id)")

        if let connectionManager = connections[id] {
            await connectionManager.stop()
        }

        if let task = connectionTasks[id] {
            task.cancel()
        }

        connections.removeValue(forKey: id)
        connectionTasks.removeValue(forKey: id)
        unapprovedConnections.remove(id)
        cancelSetupTimeout(for: id)

        // Release the connection's approval dialog, if no other connection waits on it,
        // and its place in the record of credential sessions.
        awaitingApproval.remove(id)
        await connectionClosedHandler?(id)
    }

    // Handle new incoming connections.
    private func handleNewConnection(_ descriptor: Int32) async {
        let connectionID = UUID()
        log.info("Handling new connection: \(connectionID)")

        switch ConnectionAdmission.decide(isEnabled: isEnabledState, unapprovedCount: unapprovedConnections.count) {
        case .accept:
            unapprovedConnections.insert(connectionID)
        case .reject(.disabled):
            log.notice("Rejected connection \(connectionID): iMCP is disabled")
            close(descriptor)
            return
        case .reject(.tooManyUnapproved):
            log.notice("Rejected connection \(connectionID): too many connections are waiting for approval")
            close(descriptor)
            return
        }

        // Check the client's code signature before reading anything from it.
        let hello: LocalSocketHello
        let verification: ClientVerification
        do {
            (hello, verification) = try await Self.admit(descriptor)
        } catch {
            log.error(
                "Rejected connection \(connectionID): \(String(describing: error), privacy: .public)"
            )
            unapprovedConnections.remove(connectionID)
            close(descriptor)
            return
        }
        log.debug(
            "Connection \(connectionID) sent hello version \(hello.version), credential: \(hello.credential != nil)"
        )
        Self.logVerification(verification, hello: hello, connectionID: connectionID)

        // The server can stop while the hello is read.
        guard isRunningState else {
            unapprovedConnections.remove(connectionID)
            close(descriptor)
            return
        }

        // A login or a logout gets lines of its own in answer, and no MCP session.
        let prompts: Bool
        switch hello.purpose {
        case .session(let sessionPrompts):
            prompts = sessionPrompts
        case .login(showsCode: true):
            await login(connectionID, descriptor: descriptor)
            return
        case .login(showsCode: false):
            // The end of the connection makes such an `imcp` say to check that iMCP is up to date.
            // It would misread a line that it doesn't know.
            log.error("Rejected connection \(connectionID): its login can't show a code")
            unapprovedConnections.remove(connectionID)
            close(descriptor)
            return
        case .logout:
            let reply = await logoutHandler?(hello.credential) ?? LocalSocketReply(error: LocalSocketReply.failed)
            _ = await Self.finish(descriptor, with: reply)
            unapprovedConnections.remove(connectionID)
            return
        case nil:
            log.error("Rejected connection \(connectionID): its hello asks for both a login and a logout")
            unapprovedConnections.remove(connectionID)
            close(descriptor)
            return
        }

        let connectionManager = MCPConnectionManager(
            connectionID: connectionID,
            descriptor: descriptor,
            parentManager: self
        )

        connections[connectionID] = connectionManager

        // Drive the MCP handshake and approval flow.
        // `start` returns once the server's message loop runs;
        // the approval handler runs later, when the initialize request arrives.
        let task = Task {
            defer {
                self.connectionTasks.removeValue(forKey: connectionID)
            }

            do {
                guard let approvalHandler = self.connectionApprovalHandler else {
                    log.error("No connection approval handler set, rejecting connection")
                    await removeConnection(connectionID)
                    return
                }

                try await connectionManager.start { clientInfo in
                    await self.awaitApproval(for: connectionID) {
                        await approvalHandler(connectionID, clientInfo, hello.credential, verification, prompts)
                    }
                }

                log.notice("Connection \(connectionID) started")
            } catch {
                log.error("Failed to establish connection \(connectionID): \(error)")
                await removeConnection(connectionID)
            }
        }

        connectionTasks[connectionID] = task

        // Time out stalled setups to avoid orphaned connections.
        scheduleSetupTimeout(for: connectionID, after: Self.setupTimeout)
    }

    /// Runs a login on a connection and closes it.
    ///
    /// The new credential counts only when `imcp` says that it saved it.
    /// Until then the earlier login stays, and after a failure the new record is removed.
    private func login(_ connectionID: UUID, descriptor: Int32) async {
        let outcome = await loginOutcome(connectionID, descriptor: descriptor)
        guard case .approved(let credential) = outcome else {
            log.notice("Login on connection \(connectionID) ended: \(outcome.reply.error ?? "", privacy: .public)")
            unapprovedConnections.remove(connectionID)
            _ = await Self.finish(descriptor, with: outcome.reply)
            return
        }

        let isSaved = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: CommandLineClient.deliver(credential, to: descriptor))
            }
        }
        loginConnection = nil
        unapprovedConnections.remove(connectionID)
        log.notice("Login on connection \(connectionID) approved, saved: \(isSaved)")
        guard isSaved else {
            _ = await logoutHandler?(credential)
            close(descriptor)
            return
        }
        let reply = await completeLoginHandler?(credential) ?? LocalSocketReply(error: LocalSocketReply.failed)
        _ = await Self.finish(descriptor, with: reply)
    }

    /// Asks the person about a login. After an approval, ``loginConnection`` stays set.
    private func loginOutcome(_ connectionID: UUID, descriptor: Int32) async -> CommandLineClient.LoginOutcome {
        // iMCP can be turned off while the hello is read.
        guard isEnabledState, let loginHandler else { return .disabled }
        guard loginConnection == nil else { return .busy }
        loginConnection = connectionID

        // Close the dialog if `imcp` quits, or if the server stops.
        awaitingApproval.insert(connectionID)
        let closedHandler = connectionClosedHandler
        let monitor = SocketPeerMonitor(descriptor: descriptor) {
            Task { await closedHandler?(connectionID) }
        }
        var outcome = await loginHandler(
            connectionID,
            { LocalSocketReply(code: $0.digits).write(to: descriptor) },
            { LocalSocket.isPeerWaiting(on: descriptor) }
        )
        await monitor.stop()
        awaitingApproval.remove(connectionID)

        // The person can turn iMCP off while the dialog is open.
        if !isEnabledState || !isRunningState {
            if case .approved(let credential) = outcome {
                _ = await logoutHandler?(credential)
            }
            outcome = .disabled
        }
        if case .approved = outcome { return outcome }
        loginConnection = nil
        return outcome
    }

    /// Writes `reply` to a connection that asked for a login or a logout, and closes it.
    ///
    /// - Returns: Whether the whole reply was written.
    private nonisolated static func finish(_ descriptor: Int32, with reply: LocalSocketReply) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let isDelivered = reply.write(to: descriptor)
                close(descriptor)
                continuation.resume(returning: isDelivered)
            }
        }
    }

    /// Runs the approval handler for a connection under the approval timeout.
    /// Returns how iMCP admitted the connection, or `nil` if it's denied.
    private func awaitApproval(
        for connectionID: UUID,
        _ handler: () async -> ClientAdmission?
    ) async -> ClientAdmission? {
        guard !removedConnections.contains(connectionID) else { return nil }
        guard isEnabledState else {
            log.notice("Denied connection \(connectionID): iMCP is disabled")
            return nil
        }

        // From here the wait is on a person, not the client.
        scheduleSetupTimeout(for: connectionID, after: Self.approvalTimeout)
        awaitingApproval.insert(connectionID)
        let admission = await handler()
        awaitingApproval.remove(connectionID)

        guard let admission, !removedConnections.contains(connectionID) else { return nil }
        cancelSetupTimeout(for: connectionID)
        unapprovedConnections.remove(connectionID)
        log.notice("Connection \(connectionID) approved")
        return admission
    }

    /// Checks that `imcp-server` is on the other end of `descriptor`, reads its hello,
    /// and checks the evidence in the hello about the client that started `imcp-server`.
    ///
    /// The checks block, so they run off the actor.
    /// The evidence is checked on every connection, not only at approval.
    private nonisolated static func admit(
        _ descriptor: Int32
    ) async throws -> (hello: LocalSocketHello, verification: ClientVerification) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        let token = try LocalSocket.peerAuditToken(of: descriptor)
                        try CodeRequirement.check(
                            auditToken: token,
                            against: CodeRequirement.client,
                            usesDynamicCode: true
                        )
                        let line = try LocalSocket.readLine(
                            from: descriptor,
                            maximumLength: LocalSocketHello.maximumLength,
                            timeout: .seconds(5)
                        )
                        let hello = try LocalSocketHello.decode(line)
                        // `imcp-server` passed the signature check, so the app trusts its report.
                        // The app checks the process tree itself,
                        // and the tokens through the signature service outside App Sandbox.
                        let verification = ClientVerification.verify(
                            hello.evidence,
                            serverProcessID: LocalSocket.processID(of: token),
                            using: SignatureServiceVerifier()
                        )
                        return (hello, verification)
                    }
                )
            }
        }
    }

    /// Logs the signing facts of a connection's client, without paths, arguments, or environment.
    ///
    /// A client that isn't verified gets the approval dialog for an unverified app,
    /// so the log names the failed check at a level that `log show` includes by default.
    private nonisolated static func logVerification(
        _ verification: ClientVerification,
        hello: LocalSocketHello,
        connectionID: UUID
    ) {
        let description = verification.logDescription(
            evidence: hello.evidence,
            unidentifiedReason: hello.unidentifiedReason
        )
        if verification.verifiedClient != nil {
            log.info("Connection \(connectionID) \(description, privacy: .public)")
        } else {
            log.notice("Connection \(connectionID) \(description, privacy: .public)")
        }
    }

    /// Closes the connection after `timeout` unless it's approved by then.
    /// Any previous timer for it is replaced.
    private func scheduleSetupTimeout(for connectionID: UUID, after timeout: Duration) {
        setupTimeoutTasks[connectionID]?.cancel()
        setupTimeoutTasks[connectionID] = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self.setupTimeoutTasks.removeValue(forKey: connectionID)

            if self.unapprovedConnections.contains(connectionID) {
                log.warning("Connection \(connectionID) wasn't approved in time, closing it")
                await removeConnection(connectionID)
            }
        }
    }

    private func cancelSetupTimeout(for connectionID: UUID) {
        setupTimeoutTasks.removeValue(forKey: connectionID)?.cancel()
    }

    /// Registers the handlers for an approved connection.
    /// Each handler checks `gate` again,
    /// so that no request reaches a tool before approval.
    func registerHandlers(
        for server: MCP.Server,
        connectionID: UUID,
        client: ToolCallClient,
        gate: ConnectionApprovalGate,
        calls: ConnectionToolCalls
    ) async {
        let clientLabel = client.logLabel
        let clientName = client.privateLogName
        let loggableToolNames = LoggableToolNames(services: services)

        await server.withApprovedMethodHandler(ListPrompts.self, gate: gate) { _ in
            log.debug("Handling ListPrompts request for \(connectionID)")
            return ListPrompts.Result(prompts: [])
        }

        await server.withApprovedMethodHandler(ListResources.self, gate: gate) { _ in
            log.debug("Handling ListResources request for \(connectionID)")
            // The widgets hold none of the user's data, so every client may read them.
            return ListResources.Result(resources: AppWidget.allCases.filter { $0.html != nil }.map(\.resource))
        }

        await server.withApprovedMethodHandler(ReadResource.self, gate: gate) { params in
            log.debug("Handling ReadResource request for \(connectionID): \(params.uri)")
            guard let widget = AppWidget(uri: params.uri), let contents = widget.contents(for: params.uri) else {
                throw MCPError.invalidParams("Unknown resource: \(params.uri)")
            }
            return contents
        }

        await server.withApprovedMethodHandler(ListTools.self, gate: gate) { [weak self] _ in
            guard let self = self else {
                return ListTools.Result(tools: [])
            }

            log.debug("Handling ListTools request for \(connectionID)")

            var tools: [MCP.Tool] = []
            if await self.isEnabledState {
                for service in await self.services {
                    let serviceId = String(describing: type(of: service))

                    // Read binding on the actor for consistency.
                    if let isServiceEnabled = await self.serviceBindings[serviceId]?.wrappedValue,
                        isServiceEnabled
                    {
                        for tool in service.listedTools() {
                            if await self.disabledTools.contains(tool.name) {
                                log.debug("Skipping disabled tool: \(tool.name)")
                                continue
                            }
                            log.debug("Adding tool: \(tool.name)")
                            tools.append(try tool.listing(meta: AppWidget.toolMeta(for: tool)))
                        }
                    }
                }
            }

            log.info("Returning \(tools.count) available tools for \(connectionID)")
            return ListTools.Result(tools: tools)
        }

        await server.withToolCallHandler(
            gate: gate,
            connectionID: connectionID,
            client: client,
            calls: calls
        ) { [weak self] params in
            guard let self = self else {
                return CallTool.Result(
                    content: [.text(text: "Server unavailable", annotations: nil, _meta: nil)],
                    isError: true
                )
            }

            // The handler needs the main actor, which an open alert can hold for as long as it's on screen,
            // so the call doesn't wait for it.
            if let connectionUsedHandler = await self.connectionUsedHandler {
                Task { await connectionUsedHandler(connectionID) }
            }

            let toolName = loggableToolNames.label(for: params.name)
            log.notice(
                "Tool call received from \(connectionID), client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash)): \(toolName, privacy: .public)"
            )

            guard await self.isEnabledState else {
                log.notice(
                    "Tool call rejected: \(toolName, privacy: .public) for client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash)), iMCP is disabled"
                )
                return CallTool.Result(
                    refusal: .disabled,
                    text: "iMCP is currently disabled. Please enable it to use tools."
                )
            }

            if await self.disabledTools.contains(params.name) {
                log.notice(
                    "Tool call rejected: \(toolName, privacy: .public) for client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash)), the tool is disabled"
                )
                return CallTool.Result(
                    refusal: .toolDisabled,
                    text: "Tool \(params.name) is currently disabled in iMCP settings."
                )
            }

            for service in await self.services {
                let serviceId = String(describing: type(of: service))

                // Read binding on the actor for consistency.
                if let isServiceEnabled = await self.serviceBindings[serviceId]?.wrappedValue,
                    isServiceEnabled
                {
                    let viewData = ToolViewDataBox()
                    guard
                        let result = try await CallTool.Result.forToolCall(
                            named: toolName,
                            connectionID: connectionID,
                            clientLabel: clientLabel,
                            clientName: clientName,
                            resultMeta: {
                                service.tools.first(where: { $0.name == params.name }).flatMap {
                                    AppWidget.resultMeta(for: $0, viewData: viewData.data)
                                }
                            },
                            operation: {
                                try await ToolCallContext.$viewData.withValue(viewData) {
                                    try await service.call(
                                        tool: params.name,
                                        with: params.arguments ?? [:]
                                    )
                                }
                            }
                        )
                    else {
                        continue
                    }
                    return result
                }
            }

            // Say why no service answered, so that an intermittent failure can be traced.
            let owner = await self.services.first { $0.tools.contains { $0.name == params.name } }
            if let owner {
                let serviceId = String(describing: type(of: owner))
                let binding = await self.serviceBindings[serviceId]
                let state = binding.map { $0.wrappedValue ? "on" : "off" } ?? "missing"
                log.error(
                    "Tool \(params.name, privacy: .public) belongs to \(serviceId, privacy: .public), whose binding is \(state, privacy: .public)"
                )
            }
            log.error(
                "Tool not found or service not enabled: \(toolName, privacy: .public) for client \(clientLabel, privacy: .public) \(clientName, privacy: .private(mask: .hash))"
            )
            return CallTool.Result(
                refusal: owner == nil ? .notFound : .serviceOff,
                text: "Tool not found or service not enabled: \(params.name)"
            )
        }
    }

    // Update the enabled state and notify clients.
    func setEnabled(_ enabled: Bool) async {
        // Only act on changes.
        guard isEnabledState != enabled else { return }

        isEnabledState = enabled
        log.info("iMCP enabled state changed to: \(enabled)")

        // Close the dialog of an open login, which can't be allowed now.
        if !enabled, let loginConnection {
            await connectionClosedHandler?(loginConnection)
        }

        // Notify all connected clients that the tool list has changed.
        for (_, connectionManager) in connections {
            Task {
                await connectionManager.notifyToolListChanged()
            }
        }
    }

    // Update service bindings.
    func updateServiceBindings(_ newBindings: [String: Binding<Bool>]) async {
        self.serviceBindings = newBindings
        let enabled = newBindings.filter { $0.value.wrappedValue }.keys.sorted()
        log.notice(
            "Updated service bindings: \(newBindings.count) services, on: \(enabled.joined(separator: ", "), privacy: .public)"
        )

        // This runs at launch and after each change to a service's switch.
        PhotosService.shared.warmVisionModelsIfNeeded()

        // Notify clients that tool availability may have changed.
        Task {
            for (_, connectionManager) in connections {
                await connectionManager.notifyToolListChanged()
            }
        }
    }

    // Update the disabled tool set, discarding out-of-order deliveries.
    func updateDisabledTools(_ newDisabledTools: Set<String>, generation: Int) async {
        guard generation > disabledToolsLastGeneration else { return }
        disabledToolsLastGeneration = generation

        guard disabledTools != newDisabledTools else { return }
        self.disabledTools = newDisabledTools

        // Notify clients that tool availability may have changed.
        Task {
            for (_, connectionManager) in connections {
                await connectionManager.notifyToolListChanged()
            }
        }
    }
}
