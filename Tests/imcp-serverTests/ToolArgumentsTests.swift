import EventKit
import Foundation
import XCTest

final class ToolArgumentsTests: XCTestCase {
    /// Values of every type that JSON has, except null.
    private let values: [(type: String, value: Value)] = [
        ("string", "text"), ("bool", true), ("integer", 5), ("number", 1.5), ("array", ["text"]),
        ("object", ["key": "text"]), ("data", .data(mimeType: "text/plain", Data("text".utf8))),
    ]

    private func date(_ string: String) -> Date? {
        ISO8601DateFormatter.lenientDate(fromISO8601String: string)
    }

    // MARK: - messages_fetch

    func testMessagesFiltersWithTheWrongTypeAreRejected() {
        for (name, type) in ["query": "string", "isRead": "bool", "limit": "integer", "attachments": "bool"] {
            assertRejectsOtherTypes(name, type) { _ = try MessageService.filters(from: $0) }
        }
        for limit: Value in ["5", 5.5, 1e300] {
            assertInvalid("limit has the wrong type") { try MessageService.filters(from: ["limit": limit]) }
        }
    }

    func testMessagesFilters() throws {
        let filters = try MessageService.filters(
            from: ["query": "lunch", "isRead": false, "limit": 30.0, "attachments": true]
        )
        XCTAssertEqual(filters.query, "lunch")
        XCTAssertEqual(filters.isRead, false)
        XCTAssertEqual(filters.limit, 30)
        XCTAssertTrue(filters.attachments)
        XCTAssertEqual(try MessageService.filters(from: ["limit": 5]).limit, 5)

        for arguments in absent("query", "isRead", "limit", "attachments") {
            let filters = try MessageService.filters(from: arguments)
            XCTAssertNil(filters.query)
            XCTAssertNil(filters.isRead)
            XCTAssertNil(filters.limit)
            XCTAssertFalse(filters.attachments)
        }
    }

    // MARK: - events_fetch

    func testEventsFiltersWithTheWrongTypeAreRejected() {
        for (name, type) in [
            "start": "string", "end": "string", "query": "string", "status": "string", "availability": "string",
            "includeAllDay": "bool", "hasAlarms": "bool", "isRecurring": "bool",
        ] {
            assertRejectsOtherTypes(name, type) { _ = try CalendarService.FetchFilters($0) }
        }
        assertRejectsAnythingButStrings("calendars") { _ = try CalendarService.FetchFilters($0) }
        assertRejectsStringsThatAreNotDates { _ = try CalendarService.FetchFilters($0) }
    }

    func testEventsFilters() throws {
        let filters = try CalendarService.FetchFilters([
            "start": "2026-04-15", "end": "2026-04-16T10:00:00Z", "calendars": ["Work", "Home"], "query": "lunch",
            "includeAllDay": false, "status": "confirmed", "availability": "free", "hasAlarms": true,
            "isRecurring": false,
        ])
        XCTAssertEqual(filters.start?.date, date("2026-04-15"))
        XCTAssertEqual(filters.start?.isDateOnly, true)
        XCTAssertEqual(filters.end?.date, date("2026-04-16T10:00:00Z"))
        XCTAssertEqual(filters.end?.isDateOnly, false)
        XCTAssertEqual(filters.calendars, ["Work", "Home"])
        XCTAssertEqual(filters.query, "lunch")
        XCTAssertEqual(filters.includeAllDay, false)
        XCTAssertEqual(filters.status, "confirmed")
        XCTAssertEqual(filters.availability, "free")
        XCTAssertEqual(filters.hasAlarms, true)
        XCTAssertEqual(filters.isRecurring, false)

        XCTAssertEqual(try CalendarService.FetchFilters(["calendars": []]).calendars, [])
        for arguments in absent(
            "start",
            "end",
            "calendars",
            "query",
            "includeAllDay",
            "status",
            "availability",
            "hasAlarms",
            "isRecurring"
        ) {
            let filters = try CalendarService.FetchFilters(arguments)
            XCTAssertNil(filters.start)
            XCTAssertNil(filters.end)
            XCTAssertEqual(filters.calendars, [])
            XCTAssertNil(filters.query)
            XCTAssertTrue(filters.includeAllDay)
            XCTAssertNil(filters.status)
            XCTAssertNil(filters.availability)
            XCTAssertNil(filters.hasAlarms)
            XCTAssertNil(filters.isRecurring)
        }
    }

    // MARK: - events_create

    func testEventsCreateOffersRecurrence() throws {
        let tool = try XCTUnwrap(CalendarService().tools.first { $0.name == "events_create" })
        let data = try JSONEncoder().encode(tool.inputSchema)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let properties = try XCTUnwrap(json["properties"] as? [String: Any])
        XCTAssertNotNil(properties["recurrence"])
        XCTAssertNil(properties["isRecurring"], "events_create never read isRecurring")
    }

    func testEventRecurrenceFromAnObject() throws {
        let weekly = try XCTUnwrap(
            CalendarService.recurrenceRule(from: [
                "frequency": "weekly", "interval": 2, "daysOfTheWeek": ["saturday"], "end": ["count": 10],
            ])
        )
        XCTAssertEqual(weekly.frequency, .weekly)
        XCTAssertEqual(weekly.interval, 2)
        XCTAssertEqual(weekly.daysOfTheWeek, [EKRecurrenceDayOfWeek(.saturday)])
        XCTAssertEqual(weekly.recurrenceEnd?.occurrenceCount, 10)

        let daily = try XCTUnwrap(
            CalendarService.recurrenceRule(from: [
                "frequency": "daily", "end": ["date": "2026-04-16T10:00:00Z"],
            ])
        )
        XCTAssertEqual(daily.recurrenceEnd?.endDate, date("2026-04-16T10:00:00Z"))
    }

    func testEventRecurrenceFromAString() throws {
        let rule = try XCTUnwrap(CalendarService.recurrenceRule(from: "monthly x2 last-fri"))
        XCTAssertEqual(rule.frequency, .monthly)
        XCTAssertEqual(rule.interval, 2)
        XCTAssertEqual(rule.daysOfTheWeek, [EKRecurrenceDayOfWeek(.friday, weekNumber: -1)])
        XCTAssertNil(rule.recurrenceEnd)
    }

    func testEventWithoutRecurrenceDoesNotRepeat() throws {
        for value: Value? in [nil, .null, "none"] {
            XCTAssertNil(try CalendarService.recurrenceRule(from: value))
        }
    }

    func testInvalidEventRecurrenceIsRejected() {
        let invalid: [Value] = [
            true, 5, ["weekly"], "FREQ=WEEKLY", [:], ["frequency": "hourly"],
            ["frequency": "daily", "interva": 2], ["frequency": "daily", "end": ["date": "2026-04-16", "count": 3]],
        ]
        for value in invalid {
            XCTAssertThrowsError(try CalendarService.recurrenceRule(from: value), "\(value)")
        }
    }

    // MARK: - reminders_fetch

    func testRemindersFiltersWithTheWrongTypeAreRejected() {
        for (name, type) in ["completed": "bool", "start": "string", "end": "string", "query": "string"] {
            assertRejectsOtherTypes(name, type) { _ = try RemindersService.FetchFilters($0) }
        }
        assertRejectsAnythingButStrings("lists") { _ = try RemindersService.FetchFilters($0) }
        assertRejectsStringsThatAreNotDates { _ = try RemindersService.FetchFilters($0) }
    }

    func testRemindersFilters() throws {
        let filters = try RemindersService.FetchFilters([
            "completed": false, "start": "2026-04-15T10:00:00Z", "end": "2026-04-16", "lists": ["Groceries"],
            "query": "milk",
        ])
        XCTAssertEqual(filters.completed, false)
        XCTAssertEqual(filters.start?.date, date("2026-04-15T10:00:00Z"))
        XCTAssertEqual(filters.start?.isDateOnly, false)
        XCTAssertEqual(filters.end?.date, date("2026-04-16"))
        XCTAssertEqual(filters.end?.isDateOnly, true)
        XCTAssertEqual(filters.lists, ["Groceries"])
        XCTAssertEqual(filters.query, "milk")

        XCTAssertEqual(try RemindersService.FetchFilters(["lists": []]).lists, [])
        for arguments in absent("completed", "start", "end", "lists", "query") {
            let filters = try RemindersService.FetchFilters(arguments)
            XCTAssertNil(filters.completed)
            XCTAssertNil(filters.start)
            XCTAssertNil(filters.end)
            XCTAssertEqual(filters.lists, [])
            XCTAssertNil(filters.query)
        }
    }

    // MARK: - contacts_search

    func testContactsFiltersWithTheWrongTypeAreRejected() {
        for name in ["name", "phone", "email"] {
            assertRejectsOtherTypes(name, "string") { _ = try ContactsService.searchFilters(from: $0) }
        }
        // A valid filter doesn't hide the mistyped one beside it.
        assertInvalid("phone has the wrong type") {
            try ContactsService.searchFilters(from: ["name": "Alice", "phone": 2_025_550_101])
        }
    }

    func testContactsFilters() throws {
        let filters = try ContactsService.searchFilters(
            from: ["name": " Alice ", "phone": "+12025550101", "email": " Alice@Example.com "]
        )
        XCTAssertEqual(filters.name, "Alice")
        XCTAssertEqual(filters.phone, "+12025550101")
        XCTAssertEqual(filters.email, "alice@example.com")

        let blank: [String: Value] = ["name": " ", "email": ""]
        for arguments in absent("name", "phone", "email") + [blank] {
            let filters = try ContactsService.searchFilters(from: arguments)
            XCTAssertNil(filters.name)
            XCTAssertNil(filters.phone)
            XCTAssertNil(filters.email)
        }
    }

    // MARK: - Errors

    func testServerReportsAReadableError() {
        XCTAssertEqual(
            "Error: \(ArgumentError.invalid("query has the wrong type"))",
            "Error: Invalid argument: query has the wrong type"
        )
    }

    // MARK: - Helpers

    /// Arguments that leave out the named ones, or give them as null.
    private func absent(_ names: String...) -> [[String: Value]] {
        [[:], Dictionary(uniqueKeysWithValues: names.map { ($0, .null) })]
    }

    private func assertRejectsOtherTypes(
        _ name: String,
        _ expectedType: String,
        line: UInt = #line,
        _ parse: ([String: Value]) throws -> Void
    ) {
        for (type, value) in values where type != expectedType {
            assertInvalid("\(name) has the wrong type", type, line: line) { try parse([name: value]) }
        }
    }

    private func assertRejectsAnythingButStrings(
        _ name: String,
        line: UInt = #line,
        _ parse: ([String: Value]) throws -> Void
    ) {
        let mixed: [(type: String, value: Value)] = [
            ("integers", [5]), ("string and null", ["Work", nil]), ("string and integer", ["Work", 5]),
        ]
        for (type, value) in values + mixed where type != "array" {
            assertInvalid("\(name) must be an array of strings", type, line: line) { try parse([name: value]) }
        }
    }

    private func assertRejectsStringsThatAreNotDates(
        line: UInt = #line,
        _ parse: ([String: Value]) throws -> Void
    ) {
        for name in ["start", "end"] {
            for string in ["", "tomorrow", "2026-02-30", "15/04/2026"] {
                assertInvalid("\(name) must be an ISO 8601 date", string, line: line) {
                    try parse([name: .string(string)])
                }
            }
        }
    }

    private func assertInvalid<T>(
        _ message: String,
        _ context: String = "",
        line: UInt = #line,
        _ expression: () throws -> T
    ) {
        XCTAssertThrowsError(try expression(), "\(message): \(context)", line: line) { error in
            XCTAssertEqual(error.localizedDescription, "Invalid argument: \(message)", context, line: line)
        }
    }
}
