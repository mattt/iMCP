import AppKit
import EventKit
import SwiftUI

/// The Settings pane for one service:
/// whether the service is on, and which of its tools clients can use.
struct ServiceSettingsView<Model: SettingsModel>: View {
    @ObservedObject var model: Model
    let config: ServiceConfig

    var body: some View {
        let isOn = config.binding.wrappedValue

        Form {
            Section {
                HStack(spacing: 12) {
                    ServiceIcon(config: config, isOn: isOn, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(config.name)
                            .font(.headline)
                        Text(config.summary)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    // A regular switch for the service and mini switches for its tools
                    // show which setting the others depend on.
                    Toggle(config.name, isOn: serviceBinding)
                        .toggleStyle(.switch)
                        .controlSize(.regular)
                        .labelsHidden()
                }
            }

            if config.service is HomeService {
                HomeHelperSection(isHomeOn: isOn)
            }

            if config.service is FilesService {
                FilesFoldersSection(model: model)
                    .disabled(!isOn)
            }

            if config.service is CalendarService {
                CalendarSelectionSection(model: model, isCalendarOn: isOn)
            }

            if config.service is MailService {
                MailAccountsSection(isMailOn: isOn)
            }

            let sections = ServiceToolSections(tools: config.service.tools)

            if !sections.readTools.isEmpty {
                Section {
                    ForEach(sections.readTools, id: \.name) { tool in
                        ToolRow(
                            tool: tool,
                            state: .tool(
                                isWrite: false,
                                isToolEnabled: model.isToolEnabled(tool.name),
                                isServiceOn: isOn,
                                // A tool that only reads doesn't depend on "Allow tools that make changes".
                                areWritesEnabled: false
                            ),
                            model: model
                        )
                    }
                } header: {
                    Text(sections.readToolsHeader)
                }
                .animation(.default, value: isOn)
            }

            if !sections.writeTools.isEmpty {
                WritesSection(
                    model: model,
                    service: config.service,
                    writeTools: sections.writeTools,
                    isServiceOn: isOn
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle(config.name)
    }

    // Delegate to ServerController so toggling activates the service (permission
    // prompt, revert on failure) and pushes updated bindings to connected clients.
    private var serviceBinding: Binding<Bool> {
        Binding(
            get: { config.binding.wrappedValue },
            set: { model.setService(config, enabled: $0) }
        )
    }
}

/// A tool's switch, with its title and what it does.
///
/// While "Allow tools that make changes" is off, a write tool's row is dimmed and shows no switch,
/// whether the service is on or off.
/// Otherwise, while the service is off, the row is dimmed and keeps its switch.
/// The tool keeps its own setting in all cases.
private struct ToolRow<Model: SettingsModel>: View {
    let tool: Tool
    let state: ToolSwitchState
    @ObservedObject var model: Model

    var body: some View {
        LabeledContent {
            Toggle(title, isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                // A hidden switch keeps its place, so the row doesn't move when "Allow tools that make changes" changes.
                .opacity(state.showsSwitch ? 1 : 0)
                .accessibilityHidden(!state.showsSwitch)
        } label: {
            if tool.annotations.title != nil {
                Text(title)
            } else {
                // Without a title, show the name that clients call the tool by.
                Text(title)
                    .monospaced()
            }
            Text(firstSentence(of: tool.description))
        }
        .controlSize(.mini)
        .help(tool.description)
        // A disabled switch alone looks almost the same, so dim the whole row.
        .disabled(!state.isEnabled)
        .opacity(state.isEnabled ? 1 : 0.5)
        // Without its switch, the row tells VoiceOver why the tool is off.
        .accessibilityElement(children: state.showsSwitch ? .contain : .combine)
        .accessibilityValue(state.showsSwitch ? "" : "Off because “Allow tools that make changes” is off")
        // After `disabled(_:)`, so that a dimmed row's definition can still be copied.
        .contextMenu {
            Button("Copy Tool Definition", action: copyDefinition)
        }
    }

    private var title: String {
        tool.annotations.title ?? tool.name
    }

    /// Puts the tool's `tools/list` entry on the pasteboard as JSON.
    private func copyDefinition() {
        guard let json = try? tool.definitionJSON() else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(json, forType: .string)
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { state.isOn },
            set: { model.setTool(tool.name, enabled: $0) }
        )
    }

    /// The sentence that says what a tool does.
    /// The rest of a tool's description tells clients how to call it,
    /// so Settings shows it only in the tool's help tag.
    private func firstSentence(of description: String) -> String {
        var sentence = description
        description.enumerateSubstrings(in: description.startIndex..., options: .bySentences) { substring, _, _, stop in
            if let substring {
                sentence = substring.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            stop = true
        }
        return sentence
    }
}

/// A service's symbol on a circle,
/// in the service's color while the service is on and in gray while it's off,
/// as in the menu.
struct ServiceIcon: View {
    let config: ServiceConfig
    let isOn: Bool
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: config.iconName)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .background(isOn ? config.color : .gray, in: Circle())
            .animation(.default, value: isOn)
            .accessibilityHidden(true)
    }
}

/// The tools of a service that make changes, in a section whose header holds
/// the service's "Allow tools that make changes" switch.
///
/// Services that had write tools before this setting existed start on, so an update changes nothing for them.
/// The others start off, until the person turns the switch on.
private struct WritesSection<Model: SettingsModel>: View {
    @ObservedObject var model: Model
    let service: any Service
    let writeTools: [Tool]
    let isServiceOn: Bool
    @AppStorage private var isWriteEnabled: Bool

    init(
        model: Model,
        service: any Service,
        writeTools: [Tool],
        isServiceOn: Bool
    ) {
        self.model = model
        self.service = service
        self.writeTools = writeTools
        self.isServiceOn = isServiceOn
        _isWriteEnabled = AppStorage(
            wrappedValue: service.writesEnabledByDefault,
            ServiceWrites.settingKey(forService: service.serviceID)
        )
    }

    var body: some View {
        let allowWrites = ToolSwitchState.allowWrites(
            isServiceOn: isServiceOn,
            areWritesEnabled: isWriteEnabled
        )

        Section {
            ForEach(writeTools, id: \.name) { tool in
                ToolRow(
                    tool: tool,
                    state: .tool(
                        isWrite: true,
                        isToolEnabled: model.isToolEnabled(tool.name),
                        isServiceOn: isServiceOn,
                        areWritesEnabled: isWriteEnabled
                    ),
                    model: model
                )
            }
        } header: {
            // The switch is in the header, across from the name,
            // so that this header pairs with the "Read-Only Tools" header above it.
            HStack {
                // The switch has the same name, so VoiceOver reads the name once, with the switch.
                Text(Self.title)
                    .accessibilityHidden(true)
                Spacer()
                Toggle(Self.title, isOn: allowWritesBinding(showing: allowWrites))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
            }
            .disabled(!allowWrites.isEnabled)
            .opacity(allowWrites.isEnabled ? 1 : 0.5)
        }
        .onChange(of: isWriteEnabled) {
            // Tell clients to list the tools again.
            model.toolListChanged()
        }
        .animation(.default, value: isServiceOn)
        .animation(.default, value: isWriteEnabled)
    }

    /// The setting's name, which the refusal message, the tool descriptions, and the README quote.
    private static var title: String { "Allow tools that make changes" }

    /// Shows the switch's state, and changes the stored setting.
    private func allowWritesBinding(showing state: ToolSwitchState) -> Binding<Bool> {
        Binding(
            get: { state.isOn },
            set: { isWriteEnabled = $0 }
        )
    }
}

/// Where iMCP finds iMCP Helper, which Home needs, and whether the two apps are paired.
private struct HomeHelperSection: View {
    var isHomeOn: Bool

    @State private var helperPath: String?
    @State private var isPaired = false
    @State private var isPairing = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            LabeledContent {
                Button("Choose…") {
                    do {
                        guard let url = try HomeService.shared.chooseHelper() else { return }
                        helperPath = url.path
                        errorMessage = nil
                        // Tool calls go to the running helper until Home reconnects.
                        Task {
                            do {
                                try await HomeService.shared.useChosenHelper()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                Text("iMCP Helper")
                Text(helperPath ?? "Not installed")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            LabeledContent {
                Button("Pair…") {
                    isPairing = true
                    Task {
                        defer { isPairing = false }
                        let message = "Enter the code shown in iMCP Helper's window."
                        guard await HomeService.shared.pairAskingUser(message: message) else { return }
                        isPaired = true
                        errorMessage = nil
                        do {
                            if isHomeOn { try await HomeService.shared.reconnect() }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .disabled(isPairing)
            } label: {
                Text("Pairing")
                Text(isPaired ? "Paired" : "Not paired")
            }
        } footer: {
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
            } else if helperPath == nil {
                Text("To install iMCP Helper, run Scripts/install-helper.sh from the iMCP repository.")
            }
        }
        .task {
            helperPath = HomeService.shared.helperLocation()?.path
            isPaired = HomeService.shared.hasPairingKey()
        }
    }
}

/// The folders that the Files service shares.
private struct FilesFoldersSection<Model: SettingsModel>: View {
    let model: Model
    @State private var folders: [(id: UUID, status: FilesRootStatus)] = []
    @State private var errorMessage: String?

    var body: some View {
        Section {
            if folders.isEmpty {
                Text("No folders are shared. Clients can't see any files until you add one.")
                    .foregroundStyle(.secondary)
            }
            ForEach(folders, id: \.id) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.status.name)
                        Text(folder.status.path ?? "Can't be opened")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if folder.status.state == .needsReAdd {
                            Text("Remove this folder and add it again.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Button("Remove", role: .destructive) {
                        model.stopSharingFolder(folder.id)
                        reload()
                    }
                }
            }
            Button("Add Folder…", action: addFolder)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Shared Folders")
        } footer: {
            Text(
                "Clients can read and search these folders and everything inside them, and nothing else. Remove a folder to stop sharing it. iMCP never opens a Photos library."
            )
        }
        .task { reload() }
    }

    private func reload() {
        folders = model.sharedFolders()
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Share Folder"
        panel.message = "Choose a folder to share with the apps that use iMCP."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.shareFolder(url)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}

/// Which calendars clients can see, grouped by account,
/// and whether calendars added later are shown.
///
/// Each account is a row that discloses its calendars, as in "Files & Folders" in System Settings.
/// The accounts start collapsed, and each says how many of its calendars are on.
private struct CalendarSelectionSection<Model: SettingsModel>: View {
    let model: Model
    var isCalendarOn: Bool

    private let store: CalendarSelectionStore

    @State private var selection = CalendarSelection()
    @State private var accounts: [CalendarAccount] = []
    @State private var expandedAccounts: Set<String>

    init(model: Model, isCalendarOn: Bool) {
        self.model = model
        self.isCalendarOn = isCalendarOn
        store = model.calendarSelectionStore
        _expandedAccounts = State(initialValue: model.initiallyExpandedCalendarAccounts)
    }

    /// How far a calendar's row is indented,
    /// so that its color dot lines up with its account's name after the chevron.
    private static var calendarIndent: CGFloat { 18 }

    var body: some View {
        Group {
            Section {
                if accounts.isEmpty {
                    // There are no accounts to show before iMCP has access to Calendar,
                    // or when the Mac has no event calendars.
                    Text("No calendars")
                        .foregroundStyle(.secondary)
                }

                ForEach(accounts, id: \.name) { account in
                    let isExpanded = expandedAccounts.contains(account.name)
                    AccountRow(
                        name: account.name,
                        selectedCount: selection.selectedCount(of: account.calendars),
                        totalCount: account.calendars.count,
                        isExpanded: isExpanded
                    ) {
                        withAnimation { toggleExpanded(account.name) }
                    }

                    if isExpanded {
                        ForEach(account.calendars, id: \.id) { calendar in
                            calendarRow(calendar)
                        }
                    }
                }
            } header: {
                Text("Calendars")
            } footer: {
                Text("Clients can only see and change events in the calendars that you choose.")
            }

            Section {
                Toggle("Show new calendars automatically", isOn: showsNewCalendars)
            }
        }
        .disabled(!isCalendarOn)
        .opacity(isCalendarOn ? 1 : 0.5)
        .task(id: isCalendarOn) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            reload()
        }
    }

    private func calendarRow(_ calendar: CalendarAccount.Calendar) -> some View {
        Toggle(isOn: binding(for: calendar)) {
            HStack(spacing: 6) {
                // A new calendar can have no color.
                // The dot's space stays, so that every title lines up.
                Circle()
                    .fill(calendar.color.map { Color(cgColor: $0) } ?? .clear)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(calendar.title)
            }
        }
        .padding(.leading, Self.calendarIndent)
    }

    private func toggleExpanded(_ source: String) {
        if expandedAccounts.contains(source) {
            expandedAccounts.remove(source)
        } else {
            expandedAccounts.insert(source)
        }
    }

    private var showsNewCalendars: Binding<Bool> {
        Binding(
            get: { selection.showsNewCalendars },
            set: { newValue in
                selection.setShowsNewCalendars(
                    newValue,
                    existing: accounts.flatMap(\.calendars).map(\.id)
                )
                store.selection = selection
            }
        )
    }

    private func binding(for calendar: CalendarAccount.Calendar) -> Binding<Bool> {
        Binding(
            get: { selection.isSelected(calendar.id) },
            set: { newValue in
                selection.setSelected(newValue, for: calendar.id)
                store.selection = selection
            }
        )
    }

    private func reload() {
        selection = store.selection
        accounts = model.calendarAccounts()
    }
}

/// An account in the Calendar pane: a chevron, the account's name, and how many of its calendars are on.
///
/// The whole row is one button, so a click anywhere on it expands or collapses the account,
/// and with keyboard navigation on, Tab reaches it and Space presses it.
/// VoiceOver reads it as one button with the account's name,
/// the count, and whether it is expanded.
private struct AccountRow: View {
    let name: String
    let selectedCount: Int
    let totalCount: Int
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Text(name)
                Spacer()
                Text("\(selectedCount) of \(totalCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // Without a shape, the space between the name and the count doesn't take clicks.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The label replaces the button's combined text, so VoiceOver reads the count once.
        .accessibilityLabel(name)
        .accessibilityValue(
            "\(selectedCount) of \(totalCount) selected, \(isExpanded ? "expanded" : "collapsed")"
        )
    }
}

/// The Mail accounts that clients can read, and the switch that lets iMCP use the account info in ~/Library/Accounts.
private struct MailAccountsSection: View {
    var isMailOn: Bool

    private let store = MailService.shared.accountSelectionStore
    private let detailsAccess = MailService.shared.accountDetailsAccess

    @State private var selection = MailAccountSelection()
    @State private var accounts: [MailAccountSummary] = []
    @State private var details: MailAccountDetails = .notAllowed
    @State private var areDetailsAllowed = false
    @State private var reloadToken = 0
    @State private var isTurningOnAccountDetails = false
    @State private var loadFailed = false
    @State private var showsOffer = false

    private struct ReloadKey: Hashable {
        var isMailOn: Bool
        var token: Int
    }

    var body: some View {
        Group {
            Section {
                Toggle("Fetch additional account info from ~/Library/Accounts", isOn: allowsDetails)
            } footer: {
                if details == .unreadable {
                    Text("iMCP can't read the accounts database in ~/Library/Accounts.")
                } else if showsOffer {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("NEW")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor))
                            .accessibilityLabel("New")
                        Text(
                            "Shows each account's description and email address in Settings and to MCP clients. Turning this on asks for ~/Library/Accounts."
                        )
                        Spacer(minLength: 8)
                        Button("Dismiss") { detailsAccess.markOffered() }
                            .buttonStyle(.link)
                    }
                } else if !detailsAccess.isGranted {
                    Text(
                        "Turning this on asks for ~/Library/Accounts, where macOS keeps the descriptions and email addresses of your accounts."
                    )
                }
            }

            Section {
                if loadFailed {
                    Text("iMCP can't read the Mail folder. Turn Mail off and on to choose it again.")
                        .foregroundStyle(.secondary)
                } else if accounts.isEmpty {
                    // There are no accounts to show before iMCP can read the Mail folder.
                    Text("No accounts")
                        .foregroundStyle(.secondary)
                }

                ForEach(accounts) { account in
                    Toggle(isOn: binding(for: account)) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let description = account.description {
                                Text(description)
                            }
                            if let email = account.email {
                                Text(email)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Text(account.id)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            } header: {
                Text("Accounts")
            } footer: {
                Text("Clients can only see mail in the accounts that you choose.")
            }

            Section {
                Toggle("Show new accounts automatically", isOn: showsNewAccounts)
                    // With no accounts loaded, turning this off would leave every existing account unshared.
                    .disabled(accounts.isEmpty)
            }
        }
        .disabled(!isMailOn)
        .opacity(isMailOn ? 1 : 0.5)
        .task(id: ReloadKey(isMailOn: isMailOn, token: reloadToken)) { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mailFolderAccessGranted)) { _ in
            reloadToken += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .mailAccountDetailsOfferChanged)) { _ in
            reloadToken += 1
        }
    }

    private var showsNewAccounts: Binding<Bool> {
        Binding(
            get: { selection.showsNewAccounts },
            set: { newValue in
                selection.setShowsNewAccounts(newValue, existing: accounts.map(\.id))
                store.selection = selection
            }
        )
    }

    private var allowsDetails: Binding<Bool> {
        Binding(
            get: { areDetailsAllowed },
            set: { newValue in
                if newValue {
                    // A second click while the first is still asking must not start another flow.
                    guard !isTurningOnAccountDetails else { return }
                    // The switch shows on only after the person has confirmed and the list has reloaded.
                    Task { @MainActor in await turnOnAccountDetails() }
                } else {
                    detailsAccess.setDetailsAllowed(false)
                    reloadToken += 1
                }
            }
        )
    }

    /// Turns the switch on, asking for the folder if needed,
    /// and warning first when `account.email` would change for an account.
    @MainActor
    private func turnOnAccountDetails() async {
        // Turning the switch on counts as the offer made, even when it's already granted or canceled.
        detailsAccess.markOffered()
        isTurningOnAccountDetails = true
        defer {
            isTurningOnAccountDetails = false
            reloadToken += 1
        }
        guard detailsAccess.requestGrantIfNeeded() else { return }
        do {
            let changes = try await MailService.shared.emailChangesFromAccountDetails()
            if !changes.isEmpty, !MailAccountEmailChangeAlert.confirm(changes) { return }
            detailsAccess.setDetailsAllowed(true)
        } catch {
            // Without the comparison, turning the switch on could change addresses with no warning.
            let alert = NSAlert()
            alert.messageText = "iMCP couldn't check whether email addresses would change."
            alert.informativeText = error.localizedDescription + " The switch stays off. Try again later."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func binding(for account: MailAccountSummary) -> Binding<Bool> {
        Binding(
            get: { selection.isSelected(account.id) },
            set: { newValue in
                selection.setSelected(newValue, for: account.id)
                store.selection = selection
            }
        )
    }

    private func reload() async {
        selection = store.selection
        areDetailsAllowed = detailsAccess.areDetailsAllowed
        guard isMailOn else {
            showsOffer = false
            accounts = []
            details = .notAllowed
            loadFailed = false
            return
        }
        do {
            let list = try await MailService.shared.accountSummaries()
            guard !Task.isCancelled else { return }
            accounts = list.accounts
            details = list.details
            loadFailed = false
        } catch {
            guard !Task.isCancelled else { return }
            accounts = []
            details = .notAllowed
            loadFailed = true
        }
        showsOffer = detailsAccess.shouldOffer(isMailOn: isMailOn, isMailReadable: !loadFailed && !accounts.isEmpty)
    }
}
