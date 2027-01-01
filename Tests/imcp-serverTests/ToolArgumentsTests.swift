import EventKit
import Foundation
import MapKit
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

    func testEventsFiltersWithUnknownValuesAreRejected() throws {
        assertInvalid("status must be one of: none, tentative, confirmed, canceled") {
            try CalendarService.FetchFilters(["status": "cancelled"])
        }
        assertInvalid("availability must be one of: busy, free, tentative, unavailable") {
            try CalendarService.FetchFilters(["availability": "away"])
        }
        XCTAssertEqual(try CalendarService.FetchFilters(["status": "Canceled"]).status, "canceled")
        XCTAssertEqual(try CalendarService.FetchFilters(["availability": "FREE"]).availability, "free")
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

    /// The names of the properties in a tool's input schema.
    private func properties(ofTool name: String) throws -> Set<String> {
        let tool = try XCTUnwrap(CalendarService().tools.first { $0.name == name })
        let data = try JSONEncoder().encode(tool.inputSchema)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return Set(try XCTUnwrap(json["properties"] as? [String: Any]).keys)
    }

    func testEventToolsKnowThePropertiesInTheirSchemas() throws {
        XCTAssertEqual(try properties(ofTool: "events_create"), CalendarService.createProperties)
        XCTAssertEqual(try properties(ofTool: "events_update"), CalendarService.updateProperties)
        XCTAssertEqual(try properties(ofTool: "events_delete"), CalendarService.deleteProperties)
        XCTAssertFalse(CalendarService.createProperties.contains("hasAlarms"), "events_create never read hasAlarms")
    }

    func testUnknownPropertiesAreRejected() {
        let arguments: [String: Value] = ["identifier": "id", "recurrence": "weekly mon"]
        XCTAssertNoThrow(try arguments.rejectUnknownKeys(allowed: ["identifier", "recurrence"]))
        assertInvalid(#"unknown property "recurrence""#) {
            try arguments.rejectUnknownKeys(allowed: CalendarService.updateProperties)
        }
    }

    func testEventsCreateRejectsWhatItWouldIgnore() throws {
        XCTAssertNoThrow(
            try CalendarService.checkCreateArguments([
                "title": "Lunch", "isAllDay": true, "location": "Cafe", "notes": "Bring cash", "availability": "free",
            ])
        )
        assertInvalid(#"unknown property "hasAlarms""#) {
            try CalendarService.checkCreateArguments(["hasAlarms": true])
        }
        for (name, type) in ["isAllDay": "bool", "location": "string", "notes": "string", "availability": "string"] {
            assertRejectsOtherTypes(name, type) { try CalendarService.checkCreateArguments($0) }
        }
    }

    func testEventsCreateSaysThatTheEndIsBeforeTheStart() throws {
        for arguments: [String: Value] in [
            ["start": "2026-12-28T10:00:00Z", "end": "2026-12-28T09:00:00Z"],
            ["start": "2026-12-28", "end": "2026-12-27", "isAllDay": true],
        ] {
            XCTAssertThrowsError(try CalendarService.createDates(from: arguments)) {
                XCTAssertTrue($0.localizedDescription.contains("is before start date"), "\($0)")
            }
        }
        let day = try CalendarService.createDates(from: [
            "start": "2026-12-28T10:00:00", "end": "2026-12-28", "isAllDay": true,
        ])
        XCTAssertTrue(day.endIsDateOnly)
        XCTAssertNoThrow(
            try CalendarService.createDates(from: ["start": "2026-12-28T10:00:00Z", "end": "2026-12-28T10:00:00Z"])
        )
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

    /// EventKit raises an exception for an interval that doesn't fit in 32 bits, which ends the app.
    func testRecurrenceIntervalHasAnUpperBound() throws {
        for interval in [0, 1000, 2_147_483_648] {
            XCTAssertThrowsError(
                try CalendarService.recurrenceRule(from: ["frequency": "daily", "interval": .int(interval)]),
                "\(interval)"
            )
        }
        let rule = try CalendarService.recurrenceRule(from: ["frequency": "daily", "interval": 999])
        XCTAssertEqual(rule?.interval, 999)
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

    // MARK: - Coordinates

    func testCoordinatesAcceptWholeNumbers() throws {
        let coordinate = try (["latitude": 44, "longitude": -72.5] as [String: Value]).coordinate()
        XCTAssertEqual(coordinate.latitude, 44)
        XCTAssertEqual(coordinate.longitude, -72.5)

        let object: [String: Value] = ["region": ["latitude": 44, "longitude": -72]]
        XCTAssertEqual(try object.coordinate(inObject: "region")?.longitude, -72)
        for arguments in absent("region") {
            XCTAssertNil(try arguments.coordinate(inObject: "region"))
        }
    }

    func testCoordinatesThatAreNotOnTheMapAreRejected() {
        let valid: [String: Value] = ["latitude": 44, "longitude": -72]
        let cases: [(String, Value, String)] = [
            ("latitude", 90.5, "latitude must be from -90 to 90"),
            ("longitude", -181, "longitude must be from -180 to 180"),
            ("latitude", "44", "latitude has the wrong type"),
            ("longitude", .null, "longitude is required"),
        ]
        for (name, value, message) in cases {
            assertInvalid(message) { try valid.merging([name: value]) { $1 }.coordinate() }
        }
        assertInvalid("region has the wrong type") {
            try (["region": "Vermont"] as [String: Value]).coordinate(inObject: "region")
        }
    }

    /// MapKit ends the app for these, so they have to fail before it sees them.
    func testMapImagesAndRadiusesThatMapKitCannotUseAreRejected() throws {
        let valid: [String: Value] = [
            "latitude": 44, "longitude": -72, "latitudeDelta": 1, "longitudeDelta": 0.5, "width": 200.0,
        ]
        XCTAssertEqual(try valid.mapRegion().span.latitudeDelta, 1)
        let size = try valid.mapSize(default: CGSize(width: 1024, height: 768))
        XCTAssertEqual(size, CGSize(width: 200, height: 768))
        XCTAssertEqual(try valid.radius(default: 5000), 5000)

        for delta: Value in [-1, 500] {
            assertInvalid("latitudeDelta must be from 0 to 180") {
                try valid.merging(["latitudeDelta": delta]) { $1 }.mapRegion()
            }
        }
        assertInvalid("width and height must be more than 0") {
            try valid.merging(["height": 0]) { $1 }.mapSize(default: CGSize(width: 1024, height: 768))
        }
        for radius: Value in [0, -5.5] {
            assertInvalid("radius must be more than 0") {
                try (["radius": radius] as [String: Value]).radius(default: 5000)
            }
        }
    }

    func testSearchRegionsStayOnTheMap() throws {
        func span(_ latitude: Double, _ radius: Double) throws -> MKCoordinateSpan {
            let arguments: [String: Value] = [
                "latitude": .double(latitude), "longitude": 0, "radius": .double(radius),
            ]
            return try arguments.searchRegion(default: 5000).span
        }

        let small = try span(44, 5000)
        XCTAssertEqual(small.latitudeDelta, 0.045, accuracy: 0.001)
        XCTAssertEqual(small.longitudeDelta, 0.062, accuracy: 0.001)

        for latitude in [90.0, -90, 89.99] {
            let polar = try span(latitude, 5000)
            XCTAssertEqual(polar.latitudeDelta, 0.045, accuracy: 0.001)
            XCTAssertEqual(polar.longitudeDelta, 360)
        }
        for latitude in stride(from: -90.0, through: 90, by: 7.5) {
            let largest = try span(latitude, 20_000_000)
            XCTAssertLessThanOrEqual(largest.latitudeDelta, 180)
            XCTAssertLessThanOrEqual(largest.longitudeDelta, 360)
        }
    }

    func testRadiusesLargerThanTheEarthAreRejected() {
        for radius: Value in [20_000_001, 1e300] {
            assertInvalid("radius must be at most 20000000") {
                try (["radius": radius] as [String: Value]).radius(default: 5000)
            }
        }
    }

    func testErrorsInAnObjectNameTheWholePath() {
        let arguments: [String: Value] = [
            "originCoordinates": ["latitude": 91, "longitude": 0],
            "destinationCoordinates": ["latitude": 44],
            "region": ["latitude": 44, "longitude": -72, "radius": 0],
        ]
        assertInvalid("originCoordinates.latitude must be from -90 to 90") {
            try arguments.coordinate(inObject: "originCoordinates")
        }
        assertInvalid("destinationCoordinates.longitude is required") {
            try arguments.coordinate(inObject: "destinationCoordinates")
        }
        assertInvalid("region.radius must be more than 0") {
            try arguments.object("region") { try $0.searchRegion(default: 5000) }
        }
    }

    func testDirectionsIgnoreCoordinatesBesideAnAddress() throws {
        func endpoint(_ arguments: [String: Value]) throws -> MapsService.Endpoint? {
            try MapsService.endpoint(address: "originAddress", coordinates: "originCoordinates", in: arguments)
        }

        let offTheMap: Value = ["latitude": 91, "longitude": 0]
        for coordinates: Value in [offTheMap, "Vermont", ["latitude": 44, "longitude": -72]] {
            let origin = try endpoint(["originAddress": "Burlington", "originCoordinates": coordinates])
            guard case .address("Burlington") = origin else {
                XCTFail("The address should win: \(String(describing: origin))")
                continue
            }
        }

        guard
            case .coordinate(let coordinate) = try endpoint([
                "originCoordinates": ["latitude": 44, "longitude": -72]
            ])
        else { return XCTFail("The coordinates should be used without an address") }
        XCTAssertEqual(coordinate.latitude, 44)
        XCTAssertNil(try endpoint([:]))
        assertInvalid("originCoordinates.latitude must be from -90 to 90") {
            try endpoint(["originCoordinates": offTheMap])
        }
    }

    func testSchemasGiveTheLimitsThatTheToolsEnforce() throws {
        let latitude = [-90.0, 90]
        let longitude = [-180.0, 180]
        let point = ["latitude": latitude, "longitude": longitude]
        // `LocationService` uses the same schemas, but it can start location updates when it's created.
        let services: [any Service] = [MapsService(), WeatherService()]
        let tools = Dictionary(uniqueKeysWithValues: services.flatMap(\.tools).map { ($0.name, $0) })

        for (name, object, limits) in [
            ("maps_search", "region", point),
            ("maps_directions", "originCoordinates", point),
            ("maps_directions", "destinationCoordinates", point),
            ("maps_explore", nil, point),
            (
                "maps_eta", nil,
                [
                    "originLatitude": latitude, "originLongitude": longitude,
                    "destinationLatitude": latitude, "destinationLongitude": longitude,
                ]
            ),
            (
                "maps_generate", nil,
                point.merging(["latitudeDelta": [0, 180], "longitudeDelta": [0, 360]]) { $1 }
            ),
            ("weather_current", nil, point),
            ("weather_daily", nil, point),
            ("weather_hourly", nil, point),
            ("weather_minute", nil, point),
        ] as [(String, String?, [String: [Double]])] {
            let properties = try properties(of: XCTUnwrap(tools[name], name), in: object)
            for (argument, range) in limits {
                let schema = try XCTUnwrap(properties[argument], "\(name) \(argument)")
                XCTAssertEqual(schema["minimum"] as? Double, range[0], "\(name) \(argument)")
                XCTAssertEqual(schema["maximum"] as? Double, range[1], "\(name) \(argument)")
            }
        }

        for (name, object) in [("maps_search", "region"), ("maps_explore", nil)] as [(String, String?)] {
            let radius = try XCTUnwrap(properties(of: XCTUnwrap(tools[name]), in: object)["radius"])
            XCTAssertEqual(radius["exclusiveMinimum"] as? Double, 0, name)
            XCTAssertEqual(radius["maximum"] as? Double, 20_000_000, name)
        }
        for name in ["maps_search", "maps_explore"] {
            XCTAssertEqual(try properties(of: XCTUnwrap(tools[name]))["limit"]?["minimum"] as? Int, 1, name)
        }
        let image = try properties(of: XCTUnwrap(tools["maps_generate"]))
        XCTAssertEqual(image["width"]?["minimum"] as? Int, 1)
        XCTAssertEqual(image["height"]?["minimum"] as? Int, 1)
    }

    /// `prefix(_:)` stops the app on a negative number.
    func testMapsLimitIsAtLeastOne() {
        XCTAssertEqual(["limit": 3].resultLimit(default: 5), 3)
        XCTAssertEqual([:].resultLimit(default: 5), 5)
        for limit in [0, -1, Int.min] {
            XCTAssertEqual(["limit": .int(limit)].resultLimit(default: 5), 1, "\(limit)")
        }
    }

    // MARK: - capture_take_screenshot

    /// Core Graphics numbers displays and windows with 32 bits.
    func testDisplayAndWindowIDs() throws {
        XCTAssertNil(try [:].unsignedInteger32("windowId"))
        XCTAssertEqual(try ["windowId": 42].unsignedInteger32("windowId"), 42)
        XCTAssertEqual(try ["windowId": 42.0].unsignedInteger32("windowId"), 42)
        XCTAssertEqual(try ["windowId": 4_294_967_295].unsignedInteger32("windowId"), .max)
        for id in [-1, 4_294_967_296, .min, .max] {
            assertInvalid("windowId must be from 0 to 4294967295", "\(id)") {
                try ["windowId": .int(id)].unsignedInteger32("windowId")
            }
        }
    }

    /// The schemas of a tool's arguments, or of the properties of one of its object arguments.
    private func properties(of tool: Tool, in object: String? = nil) throws -> [String: [String: Any]] {
        let data = try JSONEncoder().encode(tool.inputSchema)
        var schema = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if let object {
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            schema = try XCTUnwrap(properties[object] as? [String: Any])
        }
        return try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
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
