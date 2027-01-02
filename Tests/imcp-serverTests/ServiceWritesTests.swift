import Foundation
import MCP
import XCTest

/// These tests use a private `UserDefaults` suite and fake services; they change no real data.
final class ServiceWritesTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ServiceWritesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// A service with one read tool, one tool that says it writes,
    /// and one that doesn't say either way, which MCP treats as a write.
    private final class FakeService: Service, @unchecked Sendable {
        let writesEnabledByDefault: Bool
        let ran = OSAllocatedCounter()

        init(writesEnabledByDefault: Bool) {
            self.writesEnabledByDefault = writesEnabledByDefault
        }

        var tools: [Tool] {
            Tool(
                name: "fake_read",
                description: "Reads",
                inputSchema: .object(properties: [:], additionalProperties: false),
                annotations: .init(readOnlyHint: true, openWorldHint: false)
            ) { _ in
                self.ran.increment()
                return "read"
            }
            Tool(
                name: "fake_write",
                description: "Writes",
                inputSchema: .object(properties: [:], additionalProperties: false),
                annotations: .init(readOnlyHint: false, destructiveHint: true, openWorldHint: false)
            ) { _ in
                self.ran.increment()
                return "wrote"
            }
            Tool(
                name: "fake_unmarked",
                description: "Doesn't say",
                inputSchema: .object(properties: [:], additionalProperties: false),
                annotations: .init(destructiveHint: true, openWorldHint: false)
            ) { _ in
                self.ran.increment()
                return "wrote"
            }
        }
    }

    private func listed(_ service: FakeService) -> Set<String> {
        Set(service.listedTools(defaults: defaults).map(\.name))
    }

    // MARK: - Classification

    func testAToolThatDoesNotSayItOnlyReadsIsAWrite() {
        let service = FakeService(writesEnabledByDefault: true)
        XCTAssertEqual(service.writeToolNames, ["fake_write", "fake_unmarked"])
        XCTAssertTrue(service.hasWriteTools)
    }

    func testShippedServicesClassifyTheirWriteTools() {
        XCTAssertEqual(
            MusicService.shared.writeToolNames,
            ["music_control", "music_library_add", "music_playlist_create", "music_playlist_add_tracks"]
        )
        XCTAssertEqual(MailService.shared.writeToolNames, ["mail_compose"])
    }

    /// The camera, microphone, and screen tools need "Allow tools that make changes", like any write.
    func testCaptureToolsAreWrites() {
        let annotations = CaptureConfirmation.annotations(title: "Take Picture")
        XCTAssertEqual(annotations.readOnlyHint, false)
        XCTAssertEqual(annotations.destructiveHint, false)
        let tool = Tool(
            name: "capture_take_picture",
            description: "Takes a picture.",
            inputSchema: .object(properties: [:], additionalProperties: false),
            annotations: annotations
        ) { _ in "captured" }
        XCTAssertTrue(tool.isWrite)
    }

    // MARK: - Defaults

    func testServicesThatAlreadyHadWritesStartWithThemOn() {
        XCTAssertTrue(MailService.shared.writesEnabledByDefault)
    }

    /// Music's write tools are off for new installs, and stay on for installs that used Music before.
    func testMusicWritesAreOffForNewInstallsOnly() {
        let music = MusicService.shared
        XCTAssertFalse(music.writesEnabledByDefault)
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        XCTAssertFalse(music.areWritesEnabled(defaults: defaults))

        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: "musicEnabled")
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        XCTAssertTrue(music.areWritesEnabled(defaults: defaults))

        // Someone who has Music off gets the new default, also when they turn it on later.
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(false, forKey: "musicEnabled")
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        defaults.set(true, forKey: "musicEnabled")
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        XCTAssertFalse(music.areWritesEnabled(defaults: defaults))

        // A choice the person made is kept, and the step runs once.
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: "musicEnabled")
        ServiceWrites.setEnabled(false, serviceID: music.serviceID, defaults: defaults)
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        XCTAssertFalse(music.areWritesEnabled(defaults: defaults))
        defaults.removeObject(forKey: ServiceWrites.settingKey(forService: music.serviceID))
        ServiceWrites.keepEarlierDefault(true, serviceID: music.serviceID, ifOn: "musicEnabled", defaults: defaults)
        XCTAssertFalse(music.areWritesEnabled(defaults: defaults))
    }

    func testANewServiceWithWritesStartsWithThemOff() {
        let service = FakeService(writesEnabledByDefault: false)
        XCTAssertFalse(service.areWritesEnabled(defaults: defaults))
        XCTAssertEqual(listed(service), ["fake_read"])
    }

    func testAChoiceOverridesTheDefaultEitherWay() {
        let off = FakeService(writesEnabledByDefault: true)
        ServiceWrites.setEnabled(false, serviceID: off.serviceID, defaults: defaults)
        XCTAssertFalse(off.areWritesEnabled(defaults: defaults))

        defaults.removePersistentDomain(forName: suiteName)
        let on = FakeService(writesEnabledByDefault: false)
        ServiceWrites.setEnabled(true, serviceID: on.serviceID, defaults: defaults)
        XCTAssertTrue(on.areWritesEnabled(defaults: defaults))
    }

    // MARK: - Names in the log

    /// A tool that is off keeps its name in the log, and text that a client makes up doesn't appear.
    func testLogNamesOnlyTheToolsThatServicesHave() {
        let service = FakeService(writesEnabledByDefault: false)
        XCTAssertFalse(service.isToolListed("fake_write", defaults: defaults))

        let names = LoggableToolNames(services: [service])
        XCTAssertEqual(names.label(for: "fake_read"), "fake_read")
        XCTAssertEqual(names.label(for: "fake_write"), "fake_write")
        XCTAssertEqual(names.label(for: "alice@example.com"), "unknown tool")
    }

    // MARK: - Listing and refusing

    func testListingHidesWriteToolsWhileOffAndShowsThemWhenOn() {
        let service = FakeService(writesEnabledByDefault: false)
        XCTAssertFalse(service.isToolListed("fake_write", defaults: defaults))
        XCTAssertFalse(service.isToolListed("fake_unmarked", defaults: defaults))
        XCTAssertTrue(service.isToolListed("fake_read", defaults: defaults))

        ServiceWrites.setEnabled(true, serviceID: service.serviceID, defaults: defaults)
        XCTAssertEqual(listed(service), ["fake_read", "fake_write", "fake_unmarked"])
    }

    func testCallsToWriteToolsAreRefusedWhileOffAndChangeNothing() async throws {
        let service = FakeService(writesEnabledByDefault: false)
        for name in ["fake_write", "fake_unmarked"] {
            do {
                _ = try await service.call(tool: name, with: [:], defaults: defaults)
                XCTFail("\(name) ran while writes were off")
            } catch {
                XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: name))
                XCTAssertTrue("\(error)".contains("Allow tools that make changes"))
            }
        }
        XCTAssertEqual(service.ran.value, 0)

        let value = try await service.call(tool: "fake_read", with: [:], defaults: defaults)
        XCTAssertEqual(value, "read")
        XCTAssertEqual(service.ran.value, 1)
    }

    func testCallsRunOnceWritesAreOnAndStopWhenTurnedOffAgain() async throws {
        let service = FakeService(writesEnabledByDefault: false)
        ServiceWrites.setEnabled(true, serviceID: service.serviceID, defaults: defaults)
        let value = try await service.call(tool: "fake_write", with: [:], defaults: defaults)
        XCTAssertEqual(value, "wrote")

        ServiceWrites.setEnabled(false, serviceID: service.serviceID, defaults: defaults)
        do {
            _ = try await service.call(tool: "fake_write", with: [:], defaults: defaults)
            XCTFail("ran after writes were turned off")
        } catch {
            XCTAssertTrue(error is WritesDisabledError)
        }
    }

    func testAnUnknownToolStillGetsNoAnswer() async throws {
        let service = FakeService(writesEnabledByDefault: false)
        let value = try await service.call(tool: "nope", with: [:], defaults: defaults)
        XCTAssertNil(value)
    }

    func testSettingsAreKeptPerService() {
        let a = FakeService(writesEnabledByDefault: false)
        ServiceWrites.setEnabled(true, serviceID: "OtherService", defaults: defaults)
        XCTAssertFalse(a.areWritesEnabled(defaults: defaults))
        XCTAssertEqual(ServiceWrites.settingKey(forService: "NotesService"), "writesEnabled.NotesService")
    }

    // MARK: - Settings pane

    func testSettingsPutsReadToolsAndWriteToolsInTheirOwnSections() {
        let sections = ServiceToolSections(tools: FakeService(writesEnabledByDefault: true).tools)
        XCTAssertEqual(sections.readTools.map(\.name), ["fake_read"])
        XCTAssertEqual(sections.writeTools.map(\.name), ["fake_write", "fake_unmarked"])
        XCTAssertEqual(sections.readToolsHeader, "Read-Only Tools")
    }

    func testAServiceWithOnlyOneKindOfToolHasOneSection() {
        let reads = ServiceToolSections(tools: FakeService(writesEnabledByDefault: true).tools.filter { !$0.isWrite })
        XCTAssertEqual(reads.readTools.map(\.name), ["fake_read"])
        XCTAssertTrue(reads.writeTools.isEmpty)
        // Without write tools, "Read-Only" says nothing, so the section is just "Tools".
        XCTAssertEqual(reads.readToolsHeader, "Tools")

        let writes = ServiceToolSections(tools: FakeService(writesEnabledByDefault: true).tools.filter(\.isWrite))
        XCTAssertTrue(writes.readTools.isEmpty)
        XCTAssertEqual(writes.writeTools.map(\.name), ["fake_write", "fake_unmarked"])
    }

    func testAllowWritesIsDimmedWithItsStoredStateWhileTheServiceIsOff() {
        XCTAssertEqual(
            ToolSwitchState.allowWrites(isServiceOn: false, areWritesEnabled: true),
            ToolSwitchState(isOn: true, isEnabled: false)
        )
        XCTAssertEqual(
            ToolSwitchState.allowWrites(isServiceOn: false, areWritesEnabled: false),
            ToolSwitchState(isOn: false, isEnabled: false)
        )
        XCTAssertEqual(
            ToolSwitchState.allowWrites(isServiceOn: true, areWritesEnabled: true),
            ToolSwitchState(isOn: true, isEnabled: true)
        )
        XCTAssertEqual(
            ToolSwitchState.allowWrites(isServiceOn: true, areWritesEnabled: false),
            ToolSwitchState(isOn: false, isEnabled: true)
        )
    }

    func testAWriteToolShowsNoSwitchWhileWritesAreOff() {
        for isServiceOn in [false, true] {
            for isToolEnabled in [false, true] {
                XCTAssertEqual(
                    ToolSwitchState.tool(
                        isWrite: true,
                        isToolEnabled: isToolEnabled,
                        isServiceOn: isServiceOn,
                        areWritesEnabled: false
                    ),
                    // The stored setting is kept for when writes come back on.
                    ToolSwitchState(isOn: isToolEnabled, isEnabled: false, showsSwitch: false)
                )
            }
        }
    }

    func testAWriteToolShowsItsOwnSwitchWhileWritesAreOn() {
        XCTAssertEqual(
            ToolSwitchState.tool(isWrite: true, isToolEnabled: true, isServiceOn: true, areWritesEnabled: true),
            ToolSwitchState(isOn: true, isEnabled: true)
        )
        XCTAssertEqual(
            ToolSwitchState.tool(isWrite: true, isToolEnabled: false, isServiceOn: true, areWritesEnabled: true),
            ToolSwitchState(isOn: false, isEnabled: true)
        )
        // While the service is off, the row is dimmed but keeps its switch.
        XCTAssertEqual(
            ToolSwitchState.tool(isWrite: true, isToolEnabled: true, isServiceOn: false, areWritesEnabled: true),
            ToolSwitchState(isOn: true, isEnabled: false)
        )
    }

    func testAReadToolDoesNotDependOnWrites() {
        XCTAssertEqual(
            ToolSwitchState.tool(isWrite: false, isToolEnabled: true, isServiceOn: true, areWritesEnabled: false),
            ToolSwitchState(isOn: true, isEnabled: true)
        )
        XCTAssertEqual(
            ToolSwitchState.tool(isWrite: false, isToolEnabled: true, isServiceOn: false, areWritesEnabled: false),
            ToolSwitchState(isOn: true, isEnabled: false)
        )
    }

    /// The server lists a tool when its service is on, `listedTools` includes it, and it isn't turned off.
    /// For every combination of the three switches, a tool's row in Settings is enabled with its switch on exactly then.
    func testEachToolSwitchShowsWhatClientsAreOffered() {
        let service = FakeService(writesEnabledByDefault: false)
        for isServiceOn in [false, true] {
            for areWritesEnabled in [false, true] {
                ServiceWrites.setEnabled(areWritesEnabled, serviceID: service.serviceID, defaults: defaults)
                for tool in service.tools {
                    for isToolEnabled in [false, true] {
                        let state = ToolSwitchState.tool(
                            isWrite: tool.isWrite,
                            isToolEnabled: isToolEnabled,
                            isServiceOn: isServiceOn,
                            areWritesEnabled: service.areWritesEnabled(defaults: defaults)
                        )
                        let isOffered =
                            isServiceOn && isToolEnabled && service.isToolListed(tool.name, defaults: defaults)
                        XCTAssertEqual(
                            state.isAvailable,
                            isOffered,
                            "\(tool.name), service \(isServiceOn), writes \(areWritesEnabled), tool \(isToolEnabled)"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Capture confirmations

    func testCaptureConfirmationsNameWhatWillBeCaptured() {
        let picture = CaptureConfirmation.picture(camera: "FaceTime HD Camera", delay: 2.5, clientName: "Claude")
        XCTAssertEqual(picture.action, "Take Picture")
        XCTAssertEqual(picture.clientName, "Claude")
        XCTAssertEqual(picture.details.map(\.label), ["Camera", "Delay"])
        XCTAssertEqual(picture.details.map(\.value), ["FaceTime HD Camera", "2.5 seconds"])

        let audio = CaptureConfirmation.audio(
            currentInput: "Studio Display Microphone",
            duration: 300,
            clientName: nil
        )
        XCTAssertEqual(audio.action, "Record Audio")
        XCTAssertNil(audio.clientName)
        XCTAssertEqual(
            audio.details.map(\.value),
            ["The system input when recording starts, now \"Studio Display Microphone\"", "300 seconds"]
        )
        let noInput = CaptureConfirmation.audio(currentInput: nil, duration: 10, clientName: nil)
        XCTAssertEqual(noInput.details.first?.value, "The system input when recording starts")

        XCTAssertEqual(CaptureConfirmation.seconds(1), "1 second")
        XCTAssertEqual(CaptureConfirmation.seconds(0), "0 seconds")
        XCTAssertEqual(CaptureConfirmation.seconds(0.25), "0.3 seconds")
    }

    func testScreenshotConfirmationsNameTheAppBeforeTheTitle() {
        let display = CaptureConfirmation.screenshot(.display(id: 1), clientName: nil)
        XCTAssertEqual(display.action, "Take Screenshot")
        XCTAssertEqual(display.details.map(\.value), ["The whole screen of display 1"])

        let title = String(repeating: "A long title ", count: 100)
        let window = CaptureConfirmation.screenshot(.window(id: 42, app: "Mail", title: title), clientName: nil)
        XCTAssertEqual(window.details.map(\.label), ["Captures", "App", "Window ID", "Title"])
        XCTAssertEqual(window.details.prefix(3).map(\.value), ["One window", "Mail", "42"])
        XCTAssertTrue(window.details[3].value.hasSuffix("…"))

        let untitled = CaptureConfirmation.screenshot(.window(id: 7, app: nil, title: ""), clientName: nil)
        XCTAssertEqual(untitled.details.map(\.value), ["One window", "An unknown app", "7"])

        let app = CaptureConfirmation.screenshot(
            .application(name: "Mail", bundleID: "com.apple.mail", displayID: 2),
            clientName: nil
        )
        XCTAssertEqual(app.details.map(\.label), ["Captures", "App", "Bundle ID"])
        XCTAssertEqual(
            app.details.map(\.value),
            ["The app's on-screen windows on display 2", "Mail", "com.apple.mail"]
        )

    }

    /// Approves after turning the setting off, as if the person turned it off while the window was open.
    private struct ApproveAfter: OutboundConfirming {
        let whileOpen: @Sendable () -> Void
        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            whileOpen()
            return .approved
        }
    }

    func testACaptureStopsWhenWritesAreTurnedOffWhileTheWindowIsOpen() async {
        let writes = WritesSwitch()
        do {
            try await CaptureConfirmation.approve(
                CaptureConfirmation.picture(camera: "FaceTime HD Camera", delay: 0, clientName: nil),
                tool: "capture_take_picture",
                confirmer: ApproveAfter { writes.isOn = false },
                areWritesEnabled: { writes.isOn }
            )
            XCTFail("An approved capture went ahead after writes were turned off")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "capture_take_picture"))
        }
    }

    func testACaptureGoesAheadWhenWritesStayOn() async throws {
        let writes = WritesSwitch()
        try await CaptureConfirmation.approve(
            CaptureConfirmation.picture(camera: "FaceTime HD Camera", delay: 0, clientName: nil),
            tool: "capture_take_picture",
            confirmer: ApproveAfter {},
            areWritesEnabled: { writes.isOn }
        )
    }

    func testAHomeChangeStopsWhenWritesAreTurnedOffWhileTheWindowIsOpen() async throws {
        let writes = WritesSwitch()
        let sent = OSAllocatedCounter()
        let request = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": "id"],
            names: [:],
            clientName: nil
        )
        do {
            try await HomeConfirmation.approve(
                request,
                tool: "scenes_execute",
                confirmer: ApproveAfter { writes.isOn = false },
                connect: {},
                areWritesEnabled: { writes.isOn },
                send: { sent.increment() }
            )
            XCTFail("An approved Home change went ahead after writes were turned off")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "scenes_execute"))
        }
        XCTAssertEqual(sent.value, 0)
    }

    /// The setting is read after the connection is back, immediately before the change is sent.
    func testAHomeChangeStopsWhenWritesAreTurnedOffWhileReconnecting() async throws {
        let writes = WritesSwitch()
        let sent = OSAllocatedCounter()
        let request = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": "id"],
            names: [:],
            clientName: nil
        )
        do {
            try await HomeConfirmation.approve(
                request,
                tool: "scenes_execute",
                confirmer: ApproveAfter {},
                connect: { writes.isOn = false },
                areWritesEnabled: { writes.isOn },
                send: { sent.increment() }
            )
            XCTFail("An approved Home change went ahead after writes were turned off")
        } catch {
            XCTAssertEqual(error as? WritesDisabledError, WritesDisabledError(tool: "scenes_execute"))
        }
        XCTAssertEqual(sent.value, 0)
    }

    /// A reconnect can finish after the caller cancels, and the change must not go out then.
    func testAHomeChangeStopsWhenCancelledWhileReconnecting() async throws {
        let sent = OSAllocatedCounter()
        let request = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": "id"],
            names: [:],
            clientName: nil
        )
        let change = Task {
            try await HomeConfirmation.approve(
                request,
                tool: "scenes_execute",
                confirmer: ApproveAfter {},
                connect: { withUnsafeCurrentTask { $0?.cancel() } },
                areWritesEnabled: { true },
                send: { sent.increment() }
            )
        }
        do {
            try await change.value
            XCTFail("An approved Home change went ahead after the call was cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(sent.value, 0)
    }

    func testAHomeChangeGoesAheadOnceWhenWritesStayOn() async throws {
        let writes = WritesSwitch()
        let sent = OSAllocatedCounter()
        let request = try HomeConfirmation.request(
            tool: "scenes_execute",
            input: ["scene": "id"],
            names: [:],
            clientName: nil
        )
        try await HomeConfirmation.approve(
            request,
            tool: "scenes_execute",
            confirmer: ApproveAfter {},
            connect: {},
            areWritesEnabled: { writes.isOn },
            send: { sent.increment() }
        )
        XCTAssertEqual(sent.value, 1)
    }
}

/// An "Allow tools that make changes" setting that a `Sendable` closure can turn off.
private final class WritesSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true

    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// A counter that a `Sendable` tool closure can bump.
final class OSAllocatedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// These tests encode a fake tool; they change no real data.
final class ToolDefinitionTests: XCTestCase {
    private let tool = Tool(
        name: "fake_write",
        description: "Writes a thing.",
        inputSchema: .object(
            properties: ["path": .string(description: "A/B path")],
            required: ["path"],
            additionalProperties: false
        ),
        annotations: .init(title: "Write a Thing", readOnlyHint: false, destructiveHint: true)
    ) { _ in "wrote" }

    func testTheDefinitionIsTheListedToolAsPrettyJSONWithSortedKeys() throws {
        let json = try tool.definitionJSON()

        // The same value that the server lists.
        let listed = try JSONEncoder().encode(try tool.listing())
        XCTAssertEqual(
            try JSONDecoder().decode(Value.self, from: Data(json.utf8)),
            try JSONDecoder().decode(Value.self, from: listed)
        )

        XCTAssertTrue(json.contains("\n"))
        XCTAssertTrue(json.contains("A/B path"), "slashes aren't escaped")
        let keys = ["annotations", "description", "inputSchema", "name"]
        let positions = keys.map { json.range(of: "\"\($0)\"")!.lowerBound }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertTrue(json.contains("\"title\" : \"Write a Thing\""))
    }
}
