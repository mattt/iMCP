import Foundation
import MCP
import XCTest

final class CalendarCommandTests: OrganizerCommandTestCase {
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!

    // MARK: - Parsing

    func testList() throws {
        XCTAssertEqual(try toolCall("calendar", "list"), ToolCall(tool: "calendars_list"))
        XCTAssertEqual(try toolCall("calendar", "events", "list"), ToolCall(tool: "events_fetch"))
        XCTAssertEqual(
            try toolCall(
                "calendar",
                "events",
                "list",
                "--start",
                "2026-12-26",
                "--end",
                "2026-12-27T10:00",
                "--calendar",
                "Work",
                "--calendar",
                "Home",
                "--query",
                "lunch",
                "--no-include-all-day",
                "--status",
                "canceled",
                "--availability",
                "free",
                "--has-alarms",
                "--no-recurring"
            ),
            ToolCall(
                tool: "events_fetch",
                arguments: [
                    "start": "2026-12-26", "end": "2026-12-27T10:00", "calendars": ["Work", "Home"],
                    "query": "lunch", "includeAllDay": false, "status": "canceled", "availability": "free",
                    "hasAlarms": true, "isRecurring": false,
                ]
            )
        )
        assertUsageError("calendar", "events", "list", "--status", "maybe")
    }

    func testCreate() throws {
        let required = [
            "calendar", "events", "create", "--title", "Lunch", "--start", "2026-12-28", "--end", "2026-12-29",
        ]
        let arguments: [String: Value] = ["title": "Lunch", "start": "2026-12-28", "end": "2026-12-29"]
        XCTAssertEqual(try toolCall(required), ToolCall(tool: "events_create", arguments: arguments))
        XCTAssertEqual(
            try toolCall(
                required + [
                    "--calendar", "Work", "--calendar-identifier", "c1", "--location", "Cafe", "--notes", "Bring cash",
                    "--url", "https://example.com", "--all-day", "--availability", "busy",
                    "--alarm", "10", "--alarm", "-5", "--recurrence", "weekly mon",
                ]
            ),
            ToolCall(
                tool: "events_create",
                arguments: arguments.merging([
                    "calendar": "Work", "calendarIdentifier": "c1", "location": "Cafe", "notes": "Bring cash",
                    "url": "https://example.com", "isAllDay": true, "availability": "busy",
                    "alarms": [["type": "relative", "minutes": 10], ["type": "relative", "minutes": -5]],
                    "recurrence": "weekly mon",
                ]) { $1 }
            )
        )
        XCTAssertEqual(
            try toolCall(required + ["--recurrence", #"{"frequency":"daily","end":{"count":3}}"#])
                .arguments["recurrence"],
            ["frequency": "daily", "end": ["count": 3]]
        )
        assertUsageError(required + ["--recurrence", "{"])
        assertUsageError("calendar", "events", "create", "--title", "Lunch")
    }

    func testTextCanStartWithAHyphen() throws {
        XCTAssertEqual(
            try toolCall(
                ["calendar", "events", "edit", "a", "--title", "- Trip", "--location", "- Here", "--notes", "- Milk"]
            ).arguments,
            ["identifier": "a", "title": "- Trip", "location": "- Here", "notes": "- Milk"]
        )
        XCTAssertEqual(
            try toolCall("calendar", "events", "list", "--query", "-1").arguments,
            ["query": "-1"]
        )
    }

    func testAlarmsFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let command = ["calendar", "events", "edit", "e1", "--input", file.path]

        try Data(#"[{"type":"absolute","datetime":"2026-12-28T08:00"}]"#.utf8).write(to: file)
        XCTAssertEqual(
            try toolCall(command).arguments,
            ["identifier": "e1", "alarms": [["type": "absolute", "datetime": "2026-12-28T08:00"]]]
        )
        try Data(#"{"minutes":1}"#.utf8).write(to: file)
        assertUsageError(command)
        assertUsageError(command + ["--alarm", "5"])
        assertUsageError(command + ["--no-alarms"])
    }

    func testEdit() throws {
        XCTAssertEqual(
            try toolCall(
                "calendar",
                "events",
                "edit",
                "a:b",
                "--title",
                "New",
                "--start",
                "2026-12-28T09:00",
                "--end",
                "2026-12-28T10:00",
                "--occurrence",
                "2026-12-27T09:00",
                "--span",
                "futureEvents",
                "--no-all-day",
                "--alarm",
                "5"
            ),
            ToolCall(
                tool: "events_update",
                arguments: [
                    "identifier": "a:b", "title": "New", "start": "2026-12-28T09:00", "end": "2026-12-28T10:00",
                    "occurrence": "2026-12-27T09:00", "span": "futureEvents", "isAllDay": false,
                    "alarms": [["type": "relative", "minutes": 5]],
                ]
            )
        )
        XCTAssertEqual(
            try toolCall(
                "calendar",
                "events",
                "edit",
                "a",
                "--title",
                "",
                "--location",
                "",
                "--notes",
                "",
                "--url",
                "",
                "--no-alarms"
            ).arguments,
            ["identifier": "a", "title": .null, "location": .null, "notes": .null, "url": .null, "alarms": .null]
        )
        assertUsageError("calendar", "events", "edit", "a", "--span", "thisEvent")
        assertUsageError("calendar", "events", "edit", "--title", "New")
    }

    func testDelete() throws {
        XCTAssertEqual(
            try toolCall(
                "calendar",
                "events",
                "delete",
                "a",
                "--start",
                "2026-12-28T09:00",
                "--span",
                "futureEvents"
            ),
            ToolCall(
                tool: "events_delete",
                arguments: ["identifier": "a", "start": "2026-12-28T09:00", "span": "futureEvents"]
            )
        )
        let command = try CalendarCommand.Events.Delete.parse(["a", "--start", "2026-12-28", "--span", "futureEvents"])
        XCTAssertEqual(
            command.question,
            #"Delete the event "a" that starts 2026-12-28 and every later occurrence?"#
        )
        XCTAssertEqual(try CalendarCommand.Events.Delete.parse(["a"]).question, #"Delete the event "a"?"#)
    }

    // MARK: - Text

    func testCalendarText() throws {
        let result = try JSONText(
            parsing: #"""
                [{"color":"red","identifier":"c1","isEditable":true,"source":"iCloud","title":"Work","writeAccess":"all"},
                {"identifier":"c2","source":"Other","title":"Holidays","writeAccess":"readOnly"}]
                """#
        )
        XCTAssertEqual(
            CalendarCommand.List.text(for: result, style: .plain),
            "Work  iCloud  c1\nHolidays  Other  read-only  c2"
        )
        XCTAssertEqual(
            CalendarCommand.List.text(for: result, style: TextStyle(width: 80)),
            "Work      iCloud             c1\nHolidays  Other   read-only  c2"
        )
    }

    func testEventTimes() throws {
        func time(_ json: String) throws -> String? {
            EventText.time(of: try JSONText(parsing: json), timeZone: pacific)
        }
        XCTAssertEqual(
            try time(#"{"startDate":"2026-12-26T10:00:00-08:00","endDate":"2026-12-26T18:30:00Z"}"#),
            "2026-12-26 10:00-10:30"
        )
        XCTAssertEqual(
            try time(#"{"startDate":"2026-12-26T22:00:00-08:00","endDate":"2026-12-27T01:00:00-08:00"}"#),
            "2026-12-26 22:00 to 2026-12-27 01:00"
        )
        XCTAssertEqual(
            try time(
                #"{"isAllDay":true,"startDate":"2026-12-26T00:00:00-08:00","endDate":"2026-12-26T23:59:59-08:00"}"#
            ),
            "2026-12-26"
        )
        XCTAssertEqual(
            try time(
                #"{"isAllDay":true,"startDate":"2026-12-26T00:00:00-08:00","endDate":"2026-12-28T23:59:59-08:00"}"#
            ),
            "2026-12-26 to 2026-12-28"
        )
        XCTAssertNil(try time("{}"))
        XCTAssertEqual(OrganizerText.date("2026-12-26T18:30:00.123Z", timeZone: pacific), "2026-12-26 10:30")
        XCTAssertEqual(OrganizerText.date("2026-12-26T09:30:00", timeZone: pacific), "2026-12-26 09:30")
        XCTAssertEqual(OrganizerText.date("soon", timeZone: pacific), "soon")
    }

    func testEventText() throws {
        let event = #"""
            {"@id":"e1","calendar":"Work","endDate":"2026-12-26T10:30:00","eventStatus":"EventCancelled",
            "location":"Room\n4","name":"Standup\u001b[31m","startDate":"2026-12-26T10:00:00"}
            """#
        XCTAssertEqual(
            CalendarCommand.Events.List.text(for: try JSONText(parsing: #"{"@graph":[\#(event)]}"#), style: .plain),
            "Standup[31m  2026-12-26 10:00-10:30  Work  Room 4  canceled  e1"
        )
        XCTAssertEqual(
            CalendarCommand.Events.Edit.text(for: try JSONText(parsing: event), style: .plain),
            """
            title: Standup[31m
            when: 2026-12-26 10:00-10:30
            calendar: Work
            id: e1
            eventStatus: EventCancelled
            location:
              Room
              4
            """
        )
        XCTAssertEqual(
            CalendarCommand.Events.Delete.text(
                for: try JSONText(parsing: #"{"deleted":true,"identifier":"e1"}"#),
                style: .plain
            ),
            "Deleted e1"
        )
    }

    func testRowsAreCutToTheTerminalButKeepDatesAndIdentifiers() {
        let rows = [
            OrganizerText.Row(
                name: "A name that is much too long to fit",
                when: "2026-12-26 09:30",
                details: ["Personal calendar", "Conference room"],
                id: "0123456789"
            ),
            OrganizerText.Row(name: "B", details: [nil, nil]),
        ]
        XCTAssertEqual(
            OrganizerText.list(rows, style: TextStyle(width: 80)),
            "A name that is …  2026-12-26 09:30  Personal calendar  Conference r…  0123456789\nB"
        )
        XCTAssertEqual(
            OrganizerText.list(rows, style: TextStyle(width: 40)),
            OrganizerText.list(rows, style: .plain),
            "Lines that can't fit are whole"
        )
        XCTAssertEqual(OrganizerText.list([], style: TextStyle(width: 10)), "")
    }
}
