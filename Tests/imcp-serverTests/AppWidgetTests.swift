import MCP
import XCTest

final class AppWidgetTests: XCTestCase {
    func testToolsWithTheirOwnViewNameIt() {
        XCTAssertEqual(AppWidget.kind(forTool: "notes_read"), "note")
        XCTAssertEqual(AppWidget.kind(forTool: "events_fetch"), "events")
        XCTAssertEqual(AppWidget.kind(forTool: "contacts_search"), "contacts")
        XCTAssertEqual(AppWidget.kind(forTool: "weather_daily"), "weather-daily")
        XCTAssertEqual(AppWidget.kind(forTool: "messages_fetch"), "messages-thread")
        XCTAssertEqual(AppWidget.kind(forTool: "location_geocode"), "maps-places")
    }

    func testOtherToolsGetTheGenericView() {
        XCTAssertEqual(AppWidget.kind(forTool: "reminders_fetch"), "auto")
        XCTAssertEqual(AppWidget.kind(forTool: "files_list"), "auto")
    }

    func testToolsThatReturnImagesOrAudioGetNoView() {
        for name in [
            "capture_take_screenshot", "photos_fetch", "photo_image_fetch", "voicemail_audio_fetch",
            "voice_memo_audio_fetch", "messages_attachment_read", "maps_generate", "files_read",
        ] {
            XCTAssertNil(AppWidget.kind(forTool: name), name)
            XCTAssertNil(AppWidget.resultMeta(forTool: name), name)
        }
    }

    func testResultMetaNamesTheKindAndCarriesViewData() throws {
        let colors: Value = ["Work": "#1badf8"]
        let meta = try XCTUnwrap(AppWidget.resultMeta(forTool: "events_fetch", viewData: ["calendarColors": colors]))
        XCTAssertEqual(meta.fields[AppWidget.viewKey], "events")
        XCTAssertEqual(meta.fields[AppWidget.viewDataKey], ["calendarColors": colors])

        let plain = try XCTUnwrap(AppWidget.resultMeta(forTool: "notes_read"))
        XCTAssertNil(plain.fields[AppWidget.viewDataKey])
    }

    func testWidgetIsFoundAtEarlierAddresses() {
        XCTAssertEqual(AppWidget(uri: "ui://imcp/imcp-view.html"), .view)
        XCTAssertEqual(AppWidget(uri: "ui://imcp/imcp-view-0123456789ab.html"), .view)
        XCTAssertNil(AppWidget(uri: "ui://imcp/other.html"))
        XCTAssertNil(AppWidget(uri: "file:///imcp-view.html"))
    }
}
