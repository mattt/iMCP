import MCP
import XCTest

final class AppWidgetTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "AppWidgetTests-\(UUID().uuidString)")
        defaults.set(AppWidget.CardMode.every.rawValue, forKey: AppWidget.cardModeKey)
    }

    private func tool(_ name: String, readOnly: Bool) -> Tool {
        Tool(
            name: name,
            description: "",
            inputSchema: .object(properties: [:]),
            annotations: .init(readOnlyHint: readOnly)
        ) { _ in "" }
    }

    func testToolsWithTheirOwnViewNameIt() {
        XCTAssertEqual(AppWidget.kind(forTool: "notes_read"), "note")
        XCTAssertEqual(AppWidget.kind(forTool: "events_fetch"), "events")
        XCTAssertEqual(AppWidget.kind(forTool: "contacts_search"), "contacts")
        XCTAssertEqual(AppWidget.kind(forTool: "weather_daily"), "weather-daily")
        XCTAssertEqual(AppWidget.kind(forTool: "messages_fetch"), "messages-thread")
        XCTAssertEqual(AppWidget.kind(forTool: "location_geocode"), "maps-places")
        XCTAssertEqual(AppWidget.kind(forTool: "reminders_fetch"), "reminders")
        XCTAssertEqual(AppWidget.kind(forTool: "reminders_lists"), "reminder-lists")
        XCTAssertEqual(AppWidget.kind(forTool: "calendars_list"), "calendars")
        XCTAssertEqual(AppWidget.kind(forTool: "files_list"), "files")
        XCTAssertEqual(AppWidget.kind(forTool: "scenes_list"), "home-scenes")
    }

    func testOtherToolsGetTheGenericView() {
        XCTAssertEqual(AppWidget.kind(forTool: "notes_folders"), "auto")
        XCTAssertEqual(AppWidget.kind(forTool: "files_stat"), "auto")
    }

    func testToolsThatReturnImagesOrAudioGetNoView() {
        for name in [
            "capture_take_screenshot", "photos_fetch", "photo_image_fetch", "voicemail_audio_fetch",
            "voice_memo_audio_fetch", "messages_attachment_read", "maps_generate", "files_read",
        ] {
            XCTAssertNil(AppWidget.kind(forTool: name), name)
            XCTAssertNil(AppWidget.resultMeta(for: tool(name, readOnly: true), defaults: defaults), name)
            XCTAssertEqual(AppWidget.toolMeta(for: tool(name, readOnly: true), defaults: defaults), [:], name)
        }
    }

    func testResultMetaNamesTheKindAndCarriesViewData() throws {
        let colors: Value = ["Work": "#1badf8"]
        let meta = try XCTUnwrap(
            AppWidget.resultMeta(
                for: tool("events_fetch", readOnly: true),
                viewData: ["calendarColors": colors],
                defaults: defaults
            )
        )
        XCTAssertEqual(meta.fields[AppWidget.viewKey], "events")
        XCTAssertEqual(meta.fields[AppWidget.viewDataKey], ["calendarColors": colors])

        let plain = try XCTUnwrap(AppWidget.resultMeta(for: tool("notes_read", readOnly: true), defaults: defaults))
        XCTAssertNil(plain.fields[AppWidget.viewDataKey])
    }

    func testCardsForChangesOnlyKeepCardsForChangesWithTheirOwnView() throws {
        defaults.set(AppWidget.CardMode.changes.rawValue, forKey: AppWidget.cardModeKey)

        let create = tool("reminders_create", readOnly: false)
        XCTAssertTrue(AppWidget.showsCard(for: create, defaults: defaults))
        XCTAssertNotNil(AppWidget.toolMeta(for: create, defaults: defaults)["ui"])
        XCTAssertEqual(
            AppWidget.resultMeta(for: create, defaults: defaults)?.fields[AppWidget.viewKey],
            "reminders"
        )

        // A lookup, and a change that only the generic view could show, come back as text.
        for hidden in [tool("reminders_fetch", readOnly: true), tool("files_write", readOnly: false)] {
            XCTAssertFalse(AppWidget.showsCard(for: hidden, defaults: defaults), hidden.name)
            XCTAssertEqual(AppWidget.toolMeta(for: hidden, defaults: defaults), [:], hidden.name)
            XCTAssertEqual(
                AppWidget.resultMeta(for: hidden, defaults: defaults)?.fields[AppWidget.viewKey],
                .string(AppWidget.hiddenKind),
                hidden.name
            )
        }
    }

    /// A frame that opens is never left blank, whatever the call returned.
    func testEveryToolListedWithACardHasItsResultDrawn() {
        for mode in [AppWidget.CardMode.changes, .every] {
            defaults.set(mode.rawValue, forKey: AppWidget.cardModeKey)
            for tool in [tool("reminders_create", readOnly: false), tool("reminders_fetch", readOnly: true)]
            where AppWidget.toolMeta(for: tool, defaults: defaults)["ui"] != nil {
                XCTAssertEqual(
                    AppWidget.resultMeta(for: tool, defaults: defaults)?.fields[AppWidget.viewKey],
                    "reminders",
                    "\(mode) \(tool.name)"
                )
            }
        }
    }

    func testByDefaultOnlyResultsThePersonAskedToSeeGetACard() {
        defaults.removeObject(forKey: AppWidget.cardModeKey)
        XCTAssertTrue(AppWidget.showsCard(for: tool("reminders_today", readOnly: true), defaults: defaults))
        XCTAssertFalse(AppWidget.showsCard(for: tool("reminders_create", readOnly: false), defaults: defaults))
        XCTAssertFalse(AppWidget.showsCard(for: tool("notes_read", readOnly: true), defaults: defaults))
        for name in AppWidget.askedToSee {
            XCTAssertFalse([nil, "auto"].contains(AppWidget.kind(forTool: name)), name)
        }
    }

    func testWidgetIsFoundAtEarlierAddresses() {
        XCTAssertEqual(AppWidget(uri: "ui://imcp/imcp-view.html"), .view)
        XCTAssertEqual(AppWidget(uri: "ui://imcp/imcp-view-0123456789ab.html"), .view)
        XCTAssertNil(AppWidget(uri: "ui://imcp/other.html"))
        XCTAssertNil(AppWidget(uri: "file:///imcp-view.html"))
    }
}
