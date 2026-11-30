import AppKit
import EventKit
import SwiftUI

/// The Settings pane for one service:
/// whether the service is on, and which of its tools clients can use.
struct ServiceSettingsView: View {
    @ObservedObject var serverController: ServerController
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
                FilesFoldersSection()
                    .disabled(!isOn)
            }

            if config.service is CalendarService {
                CalendarSelectionSection(isCalendarOn: isOn)
            }

            let sections = ServiceToolSections(tools: config.service.tools)

            if !sections.readTools.isEmpty {
                Section {
                    ForEach(sections.readTools, id: \.name) { tool in
                        ToolRow(
                            tool: tool,
                            state: .tool(
                                isWrite: false,
                                isToolEnabled: serverController.isToolEnabled(tool.name),
                                isServiceOn: isOn,
                                areWritesEnabled: config.service.areWritesEnabled()
                            ),
                            serverController: serverController
                        )
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tools")
                        if !isOn {
                            Text("Clients can't use these tools while \(config.name) is off.")
                                .font(.subheadline)
                                .fontWeight(.regular)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Clients can't see or call the tools that you turn off.")
                }
                .animation(.default, value: isOn)
            }

            if !sections.writeTools.isEmpty {
                WritesSection(
                    serverController: serverController,
                    service: config.service,
                    name: config.name,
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
            set: { serverController.setService(config, enabled: $0) }
        )
    }
}

/// A tool's switch, with its title and what it does.
///
/// While "Allow writes" is off, a write tool's row is dimmed and shows no switch,
/// whether the service is on or off.
/// Otherwise, while the service is off, the row is dimmed and keeps its switch.
/// The tool keeps its own setting in all cases.
private struct ToolRow: View {
    let tool: Tool
    let state: ToolSwitchState
    @ObservedObject var serverController: ServerController

    var body: some View {
        LabeledContent {
            Toggle(title, isOn: binding)
                .labelsHidden()
                .toggleStyle(.switch)
                // A hidden switch keeps its place, so the row doesn't move when "Allow writes" changes.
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
        .accessibilityValue(state.showsSwitch ? "" : "Off because “Allow writes” is off")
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
            set: { serverController.setTool(tool.name, enabled: $0) }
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

/// The "Allow writes" switch of a service that has tools that change things,
/// with those tools under it.
///
/// Services that had write tools before this setting existed start on, so an update changes nothing for them.
/// The others start off, until the person turns the switch on.
private struct WritesSection: View {
    @ObservedObject var serverController: ServerController
    let service: any Service
    let name: String
    let writeTools: [Tool]
    let isServiceOn: Bool
    @AppStorage private var isWriteEnabled: Bool

    init(
        serverController: ServerController,
        service: any Service,
        name: String,
        writeTools: [Tool],
        isServiceOn: Bool
    ) {
        self.serverController = serverController
        self.service = service
        self.name = name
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
            Toggle("Allow writes", isOn: allowWritesBinding(showing: allowWrites))
                .disabled(!allowWrites.isEnabled)
                .opacity(allowWrites.isEnabled ? 1 : 0.5)
                .onChange(of: isWriteEnabled) {
                    // Tell clients to list the tools again.
                    serverController.toolListChanged()
                }

            ForEach(writeTools, id: \.name) { tool in
                ToolRow(
                    tool: tool,
                    state: .tool(
                        isWrite: true,
                        isToolEnabled: serverController.isToolEnabled(tool.name),
                        isServiceOn: isServiceOn,
                        areWritesEnabled: isWriteEnabled
                    ),
                    serverController: serverController
                )
            }
        } footer: {
            Text(footer)
        }
        .animation(.default, value: isServiceOn)
        .animation(.default, value: isWriteEnabled)
    }

    /// Shows the switch's state, and changes the stored setting.
    private func allowWritesBinding(showing state: ToolSwitchState) -> Binding<Bool> {
        Binding(
            get: { state.isOn },
            set: { isWriteEnabled = $0 }
        )
    }

    private var footer: String {
        "Lets clients create, change, and delete things in \(name). Tools that only read are always available."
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
private struct FilesFoldersSection: View {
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
                        FilesRootStore.shared.remove(folder.id)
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
        folders = FilesRootStore.shared.summaries()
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
            try FilesRootStore.shared.add(url)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}

/// Which calendars clients can see, grouped by account.
///
/// Each account is a row that discloses its calendars, as in "Files & Folders" in System Settings.
/// The accounts start collapsed, and each says how many of its calendars are on.
private struct CalendarSelectionSection: View {
    var isCalendarOn: Bool

    private let store = CalendarService.shared.calendarSelectionStore

    @State private var selection = CalendarSelection()
    @State private var accounts: [(source: String, calendars: [EKCalendar])] = []
    @State private var expandedAccounts: Set<String> = []

    var body: some View {
        Section {
            Toggle("Show new calendars automatically", isOn: showsNewCalendars)

            ForEach(accounts, id: \.source) { account in
                DisclosureGroup(isExpanded: isExpanded(account.source)) {
                    ForEach(account.calendars, id: \.calendarIdentifier) { calendar in
                        Toggle(isOn: binding(for: calendar)) {
                            HStack(spacing: 6) {
                                // A new calendar can have no color, so `cgColor` can be nil.
                                // The dot's space stays, so that every title lines up.
                                let color: CGColor? = calendar.cgColor
                                Circle()
                                    .fill(color.map { Color(cgColor: $0) } ?? .clear)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(calendar.title)
                            }
                        }
                    }
                } label: {
                    LabeledContent(account.source) {
                        let count = selection.selectedCount(of: account.calendars)
                        Text("\(count) of \(account.calendars.count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Calendars")
        } footer: {
            Text("Clients can only see and change events in the calendars that you choose.")
        }
        .disabled(!isCalendarOn)
        .opacity(isCalendarOn ? 1 : 0.5)
        .task(id: isCalendarOn) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            reload()
        }
    }

    private func isExpanded(_ source: String) -> Binding<Bool> {
        Binding(
            get: { expandedAccounts.contains(source) },
            set: { isExpanded in
                if isExpanded {
                    expandedAccounts.insert(source)
                } else {
                    expandedAccounts.remove(source)
                }
            }
        )
    }

    private var showsNewCalendars: Binding<Bool> {
        Binding(
            get: { selection.showsNewCalendars },
            set: { newValue in
                selection.setShowsNewCalendars(
                    newValue,
                    existing: accounts.flatMap(\.calendars).map(\.calendarIdentifier)
                )
                store.selection = selection
            }
        )
    }

    private func binding(for calendar: EKCalendar) -> Binding<Bool> {
        Binding(
            get: { selection.isSelected(calendar.calendarIdentifier) },
            set: { newValue in
                selection.setSelected(newValue, for: calendar.calendarIdentifier)
                store.selection = selection
            }
        )
    }

    private func reload() {
        selection = store.selection
        accounts = CalendarService.shared.calendarsBySource()
    }
}
