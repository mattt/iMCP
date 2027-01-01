import EventKit
import Foundation
import MCP
import XCTest

final class CalendarSelectionTests: XCTestCase {
    private struct Fake: CalendarSelectable, Equatable {
        var selectionIdentifier: String
        var selectionTitle: String
    }

    private let work = Fake(selectionIdentifier: "id-work", selectionTitle: "Work")
    private let home = Fake(selectionIdentifier: "id-home", selectionTitle: "Home")
    private let birthdays = Fake(selectionIdentifier: "id-birthdays", selectionTitle: "Birthdays")
    private var all: [Fake] { [work, home, birthdays] }

    func testOwnershipFailureIsDistinctFromReadOnlyAccess() {
        var selection = CalendarSelection()
        selection.defaultWriteAccess = .createdByIMCP
        XCTAssertThrowsError(try selection.requireWrite(work, editable: true)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .ownershipRequired(work.selectionTitle))
            XCTAssertTrue($0.localizedDescription.contains("createdByIMCP"))
        }
        XCTAssertThrowsError(try selection.requireWrite(work, editable: false)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .restricted(work.selectionTitle))
        }
        selection.defaultWriteAccess = .readOnly
        XCTAssertThrowsError(try selection.requireWrite(work, editable: true)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .restricted(work.selectionTitle))
        }
    }

    func testWriteAccessDoesNotChangeVisibility() throws {
        var selection = CalendarSelection()
        selection.defaultWriteAccess = .readOnly
        selection.writeAccess[work.selectionIdentifier] = .createdByIMCP
        selection.writeAccess[home.selectionIdentifier] = .all

        XCTAssertEqual(selection.filter(all), all)
        XCTAssertEqual(selection.access(for: "new"), .readOnly)
        XCTAssertThrowsError(try selection.requireWrite(birthdays, editable: true, creating: true))
        XCTAssertThrowsError(try selection.requireWrite(birthdays, editable: true, owned: true))
        XCTAssertThrowsError(try selection.requireWrite(work, editable: true))
        try selection.requireWrite(work, editable: true, creating: true)
        try selection.requireWrite(work, editable: true, owned: true)
        try selection.requireWrite(home, editable: true)
        XCTAssertThrowsError(try selection.requireWrite(home, editable: false, owned: true))
        XCTAssertThrowsError(try selection.requireWrite(nil as Fake?, editable: true))
        selection.setSelected(false, for: home.selectionIdentifier)
        XCTAssertThrowsError(try selection.requireWrite(home, editable: true, owned: true))
        XCTAssertEqual(selection.access(for: home.selectionIdentifier), .readOnly)
        XCTAssertEqual(
            try JSONDecoder().decode(CalendarSelection.self, from: JSONEncoder().encode(selection)),
            selection
        )
    }

    func testLegacyAndDamagedWriteSettings() throws {
        let legacy = try JSONDecoder().decode(CalendarSelection.self, from: Data(#"{"selected":[]}"#.utf8))
        try legacy.requireWrite(work, editable: true)
        for json in [
            #"{"selected":[],"writeAccess":{}}"#, #"{"selected":[],"defaultWriteAccess":"all"}"#,
            #"{"defaultWriteAccess":"readOnly","writeAccess":{}}"#,
            #"{"selected":[],"defaultWriteAccess":"unknown","writeAccess":{}}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(CalendarSelection.self, from: Data(json.utf8)))
        }
    }

    func testDestinationNeverFallsBackToAnotherAccount() throws {
        var selection = CalendarSelection()
        let other = Fake(selectionIdentifier: "another", selectionTitle: "WORK")
        XCTAssertThrowsError(try selection.destination(identifier: nil, named: "Missing", in: all)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .unknown("Missing"))
        }
        XCTAssertThrowsError(try selection.destination(identifier: nil, named: "work", in: all + [other])) {
            XCTAssertEqual($0 as? CalendarSelectionError, .ambiguous("work"))
            XCTAssertTrue($0.localizedDescription.contains("calendarIdentifier"))
        }
        selection.setSelected(false, for: other.selectionIdentifier)
        XCTAssertEqual(try selection.destination(identifier: nil, named: "WORK", in: all + [other]), work)
    }

    /// The client didn't name the calendar, so the error doesn't either.
    func testAnUnsharedDefaultCalendarIsRefusedWithoutItsTitle() throws {
        let selection = CalendarSelection(deselected: ["id-work"])
        XCTAssertEqual(try selection.defaultDestination(home), home)
        XCTAssertNil(try selection.defaultDestination(nil as Fake?))
        XCTAssertThrowsError(try selection.defaultDestination(work)) {
            XCTAssertFalse($0.localizedDescription.contains("Work"), $0.localizedDescription)
            XCTAssertTrue($0.localizedDescription.contains("calendarIdentifier"), $0.localizedDescription)
        }
    }

    func testDestinationIsNilWhenNothingIsNamed() throws {
        XCTAssertNil(try CalendarSelection().destination(identifier: nil, named: nil, in: all))
    }

    func testIdentifierSelectsOneOfTwoCalendarsWithTheSameTitle() throws {
        let selection = CalendarSelection()
        let otherWork = Fake(selectionIdentifier: "id-work-2", selectionTitle: "Work")
        let calendars = all + [otherWork]
        XCTAssertEqual(try selection.destination(identifier: "id-work-2", named: nil, in: calendars), otherWork)
        XCTAssertEqual(try selection.destination(identifier: "id-work", named: nil, in: calendars), work)
        // The identifier takes precedence over a title, even one that is ambiguous or names another calendar.
        XCTAssertEqual(try selection.destination(identifier: "id-work-2", named: "Work", in: calendars), otherWork)
        XCTAssertEqual(try selection.destination(identifier: "id-home", named: "Work", in: calendars), home)
    }

    func testUnknownIdentifierIsAnErrorEvenWithAMatchingTitle() {
        let selection = CalendarSelection()
        for identifier in ["id-missing", "", "Work"] {
            XCTAssertThrowsError(try selection.destination(identifier: identifier, named: "Work", in: all)) {
                XCTAssertEqual($0 as? CalendarSelectionError, .unknownIdentifier(identifier))
            }
        }
    }

    func testIdentifierOfAnUnsharedCalendarIsRefusedLikeAnUnknownIdentifier() {
        let otherWork = Fake(selectionIdentifier: "id-work-2", selectionTitle: "Work")
        var selection = CalendarSelection()
        selection.setSelected(false, for: otherWork.selectionIdentifier)
        XCTAssertThrowsError(
            try selection.destination(identifier: "id-work-2", named: nil, in: all + [otherWork])
        ) {
            XCTAssertEqual($0 as? CalendarSelectionError, .unknownIdentifier("id-work-2"))
        }
    }

    func testIdentifierOfARenamedUnsharedCalendarRevealsNoTitle() {
        let before = Fake(selectionIdentifier: "id-secret", selectionTitle: "Interviews")
        var selection = CalendarSelection()
        selection.setSelected(false, for: before.selectionIdentifier)
        let after = Fake(selectionIdentifier: "id-secret", selectionTitle: "Job Search")

        // The same identifier, so the errors can be compared in full.
        let identifier = before.selectionIdentifier
        var unshared: Error?
        var unknown: Error?
        XCTAssertThrowsError(try selection.destination(identifier: identifier, named: nil, in: all + [after])) {
            unshared = $0
        }
        XCTAssertThrowsError(try selection.destination(identifier: identifier, named: nil, in: all)) {
            unknown = $0
        }
        XCTAssertEqual(unshared as? CalendarSelectionError, unknown as? CalendarSelectionError)
        XCTAssertEqual(unshared?.localizedDescription, unknown?.localizedDescription)
        for title in [before.selectionTitle, after.selectionTitle] {
            XCTAssertEqual(unshared?.localizedDescription.contains(title), false)
        }
    }

    func testIdentifierDestinationGetsTheSameWriteChecksAsATitle() throws {
        let otherWork = Fake(selectionIdentifier: "id-work-2", selectionTitle: "Work")
        var selection = CalendarSelection()
        selection.writeAccess[work.selectionIdentifier] = .readOnly
        selection.writeAccess[otherWork.selectionIdentifier] = .createdByIMCP
        let calendars = all + [otherWork]

        let readOnly = try XCTUnwrap(selection.destination(identifier: "id-work", named: nil, in: calendars))
        XCTAssertThrowsError(try selection.requireWrite(readOnly, editable: true, creating: true)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .restricted("Work"))
        }

        let createdByIMCP = try XCTUnwrap(
            selection.destination(identifier: "id-work-2", named: nil, in: calendars)
        )
        try selection.requireWrite(createdByIMCP, editable: true, creating: true)
        try selection.requireWrite(createdByIMCP, editable: true, owned: true)
        XCTAssertThrowsError(try selection.requireWrite(createdByIMCP, editable: true)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .ownershipRequired("Work"))
        }
        // A calendar that its provider makes read-only.
        XCTAssertThrowsError(try selection.requireWrite(createdByIMCP, editable: false, creating: true)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .restricted("Work"))
        }
    }

    func testListedWriteAccessFollowsAllowToolsThatMakeChanges() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = CalendarService.shared

        var selection = CalendarSelection()
        selection.writeAccess[home.selectionIdentifier] = .createdByIMCP
        selection.setSelected(false, for: birthdays.selectionIdentifier)

        func fields(_ calendar: Fake, editable: Bool = true) -> [String: Value] {
            CalendarService.writeFields(
                selection.effectiveAccess(
                    for: calendar.selectionIdentifier,
                    allowsContentModifications: editable,
                    writesEnabled: service.areWritesEnabled(defaults: defaults)
                )
            )
        }
        let readOnly: [String: Value] = ["isEditable": false, "writeAccess": "readOnly"]

        ServiceWrites.setEnabled(true, serviceID: service.serviceID, defaults: defaults)
        XCTAssertEqual(fields(work), ["isEditable": true, "writeAccess": "all"])
        XCTAssertEqual(fields(home), ["isEditable": true, "writeAccess": "createdByIMCP"])
        XCTAssertEqual(fields(work, editable: false), readOnly)
        XCTAssertEqual(fields(birthdays), readOnly)

        ServiceWrites.setEnabled(false, serviceID: service.serviceID, defaults: defaults)
        for calendar in all {
            XCTAssertEqual(fields(calendar), readOnly)
        }
        // The calendar's own setting is unchanged.
        XCTAssertEqual(selection.access(for: work.selectionIdentifier), .all)
    }

    func testOwnershipFollowsSuccessfulMovesOnlyForKnownEvents() throws {
        let suite = "CreatedEvents-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CreatedEvents(defaults: defaults)
        let old = try XCTUnwrap(CreatedEvents.Key(calendar: "home", item: "one", recurring: false))
        let moved = try XCTUnwrap(CreatedEvents.Key(calendar: "work", item: "one", recurring: false))

        store.record(moved, replacing: old)
        XCTAssertFalse(store.contains(moved))
        store.record(old)
        XCTAssertFalse(store.contains(moved))
        XCTAssertTrue(CreatedEvents(defaults: defaults).contains(old))
        XCTAssertFalse(store.contains(.init(calendar: "home", item: "one", recurring: true)))
        XCTAssertFalse(store.contains(.init(calendar: "home", item: nil, recurring: false)))
        store.record(moved, replacing: old)
        XCTAssertFalse(store.contains(old))
        XCTAssertTrue(store.contains(moved))
        store.record(nil, replacing: moved)
        XCTAssertFalse(store.contains(moved))
    }

    func testEveryCalendarIsSelectedByDefault() {
        let selection = CalendarSelection()
        XCTAssertEqual(selection.filter(all), all)
    }

    func testDeselectedCalendarIsFilteredOut() {
        var selection = CalendarSelection()
        selection.setSelected(false, for: home.selectionIdentifier)
        XCTAssertEqual(selection.filter(all), [work, birthdays])
    }

    func testSelectedCountSaysHowManyOfAnAccountsCalendarsAreOn() {
        var selection = CalendarSelection()
        XCTAssertEqual(selection.selectedCount(of: all), 3)

        selection.setSelected(false, for: home.selectionIdentifier)
        XCTAssertEqual(selection.selectedCount(of: all), 2)
        XCTAssertEqual(selection.selectedCount(of: [home]), 0)

        // A calendar that iMCP hasn't seen counts only while new calendars are shown.
        selection.setShowsNewCalendars(false, existing: [work.selectionIdentifier])
        XCTAssertEqual(selection.selectedCount(of: all), 1)
    }

    func testNewCalendarsFollowTheAutomaticSetting() {
        var selection = CalendarSelection()
        selection.setSelected(false, for: home.selectionIdentifier)
        XCTAssertTrue(selection.isSelected("id-added-later"))

        selection.setShowsNewCalendars(false, existing: all.map(\.selectionIdentifier))
        XCTAssertFalse(selection.isSelected("id-added-later"))
        // Calendars that existed keep their choice.
        XCTAssertTrue(selection.isSelected(work.selectionIdentifier))
        XCTAssertFalse(selection.isSelected(home.selectionIdentifier))

        selection.setSelected(true, for: "id-added-later")
        XCTAssertTrue(selection.isSelected("id-added-later"))
    }

    func testTurningAutomaticBackOnKeepsExplicitChoices() {
        var selection = CalendarSelection()
        selection.setShowsNewCalendars(false, existing: all.map(\.selectionIdentifier))
        selection.setSelected(false, for: birthdays.selectionIdentifier)
        selection.setShowsNewCalendars(true, existing: all.map(\.selectionIdentifier))
        XCTAssertFalse(selection.isSelected(birthdays.selectionIdentifier))
        XCTAssertTrue(selection.isSelected("id-added-later"))
    }

    func testChoicesForMissingCalendarsAreHarmless() {
        var selection = CalendarSelection()
        selection.setSelected(false, for: "id-gone")
        XCTAssertEqual(selection.filter(all), all)
        // The choice returns with the calendar.
        XCTAssertFalse(selection.isSelected("id-gone"))
    }

    func testResolveMatchesTitlesCaseInsensitively() throws {
        let selection = CalendarSelection()
        XCTAssertEqual(try selection.resolve(names: ["WORK", "home"], in: all), [work, home])
    }

    func testResolveRejectsAnUnselectedCalendar() {
        var selection = CalendarSelection()
        selection.setSelected(false, for: home.selectionIdentifier)
        XCTAssertThrowsError(try selection.resolve(names: ["Work", "Home"], in: all)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .notShared("Home"))
        }
    }

    func testResolveUsesTheSelectedCalendarWhenTitlesRepeat() throws {
        let otherWork = Fake(selectionIdentifier: "id-work-2", selectionTitle: "Work")
        var selection = CalendarSelection()
        selection.setSelected(false, for: work.selectionIdentifier)
        XCTAssertEqual(try selection.resolve(names: ["Work"], in: [work, otherWork]), [otherWork])
    }

    func testResolveIgnoresNamesThatMatchNothing() throws {
        XCTAssertEqual(try CalendarSelection().resolve(names: ["Nope"], in: all), [])
    }

    func testRequireRefusesAnUnselectedCalendar() throws {
        var selection = CalendarSelection()
        selection.setSelected(false, for: home.selectionIdentifier)
        try selection.require(work)
        XCTAssertThrowsError(try selection.require(home)) {
            XCTAssertEqual($0 as? CalendarSelectionError, .notShared("Home"))
        }
    }

    func testStorePersistsTheSelection() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalendarSelectionStore(defaults: defaults)
        XCTAssertEqual(store.selection, CalendarSelection())

        var selection = CalendarSelection()
        selection.setSelected(false, for: home.selectionIdentifier)
        selection.setShowsNewCalendars(false, existing: all.map(\.selectionIdentifier))
        store.selection = selection
        XCTAssertEqual(CalendarSelectionStore(defaults: defaults).selection, selection)
    }

    func testDecodeIfPresentFillsMissingKeys() throws {
        let data = Data(#"{"deselected":["id-home"]}"#.utf8)
        let decoded = try JSONDecoder().decode(CalendarSelection.self, from: data)
        XCTAssertTrue(decoded.showsNewCalendars)
        XCTAssertFalse(decoded.isSelected(home.selectionIdentifier))
        XCTAssertTrue(decoded.isSelected(work.selectionIdentifier))
    }

    func testCorruptStoredSelectionFailsClosed() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data("{not valid json".utf8), forKey: CalendarSelectionStore.key)
        let store = CalendarSelectionStore(defaults: defaults)
        XCTAssertFalse(store.selection.showsNewCalendars)
        XCTAssertEqual(store.selection.filter(all), [])
    }

    /// A stored value with none of the known keys is corrupt, not a first run.
    func testUnknownKeysFailClosed() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data(#"{"calendars":42}"#.utf8), forKey: CalendarSelectionStore.key)
        let store = CalendarSelectionStore(defaults: defaults)
        XCTAssertFalse(store.selection.showsNewCalendars, "an unknown-key value must not share everything")
        XCTAssertEqual(store.selection.filter(all), [])
    }

    /// A stored value of the wrong type is corrupt, not a first run.
    func testWrongStoredTypeFailsClosed() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("not data", forKey: CalendarSelectionStore.key)
        let store = CalendarSelectionStore(defaults: defaults)
        XCTAssertFalse(store.selection.showsNewCalendars)
        XCTAssertEqual(store.selection.filter(all), [])
    }

    /// Only a missing key gets the first-run default.
    func testMissingKeySharesEverything() throws {
        let suite = "CalendarSelectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalendarSelectionStore(defaults: defaults)
        XCTAssertTrue(store.selection.showsNewCalendars)
        XCTAssertEqual(store.selection.filter(all).count, all.count)
    }
}

/// Tests how `events_fetch` searches a long range.
final class CalendarSearchTests: XCTestCase {
    private struct FakeEvent {
        let name: String
        let start: Date
        let end: Date
    }

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// The date that is a number of years and days after the start of 2020.
    private func date(_ years: Int, days: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2020 + years, month: 1, day: 1 + days))!
    }

    /// Searches as EventKit does: only the first four years of a range,
    /// for every event that touches them.
    private func search(
        _ events: [FakeEvent],
        from start: Date,
        to end: Date,
        onSearch: (Date, Date) -> Void = { _, _ in }
    ) throws -> [String] {
        try CalendarService.searchInParts(from: start, to: end, calendar: calendar, startDate: \.start) {
            partStart,
            partEnd in
            onSearch(partStart, partEnd)
            let limit = min(partEnd, calendar.date(byAdding: .year, value: 4, to: partStart)!)
            return events.filter { $0.start < limit && $0.end > partStart }
        }
        .map(\.name)
    }

    func testFindsEventsAfterTheFirstFourYears() throws {
        let events = [
            FakeEvent(name: "year 1", start: date(1), end: date(1, days: 1)),
            FakeEvent(name: "year 9", start: date(9), end: date(9, days: 1)),
        ]
        XCTAssertEqual(try search(events, from: date(0), to: date(10)), ["year 1", "year 9"])
    }

    /// The parts of this range meet at years 3, 6, and 9.
    func testReturnsEachEventOnce() throws {
        let events = [
            FakeEvent(name: "before the range", start: date(-1), end: date(0, days: 1)),
            FakeEvent(name: "before the range, into the second part", start: date(-1), end: date(4)),
            FakeEvent(name: "across an edge", start: date(3, days: -1), end: date(3, days: 1)),
            FakeEvent(name: "on an edge", start: date(3), end: date(3, days: 1)),
            FakeEvent(name: "on an edge, without a length", start: date(3), end: date(3)),
            FakeEvent(name: "longer than a part", start: date(4), end: date(10)),
            FakeEvent(name: "same start 1", start: date(6), end: date(6, days: 1)),
            FakeEvent(name: "same start 2", start: date(6), end: date(6, days: 1)),
        ]
        XCTAssertEqual(try search(events, from: date(0), to: date(10)), events.map(\.name))
    }

    func testPartsCoverTheWholeRange() throws {
        var parts: [[Date]] = []
        _ = try search([], from: date(0), to: date(10)) { parts.append([$0, $1]) }
        XCTAssertEqual(parts.map { $0[1] }, [date(3), date(6), date(9), date(10)])
        XCTAssertEqual(parts.first?.first, date(0))
        for (part, next) in zip(parts, parts.dropFirst()) {
            XCTAssertLessThanOrEqual(next[0], part[1])
        }
    }

    func testShortAndReversedRangesAreSearchedOnce() throws {
        for end in [date(0, days: 7), date(3), date(0), date(-10)] {
            var parts: [[Date]] = []
            _ = try search([], from: date(0), to: end) { parts.append([$0, $1]) }
            XCTAssertEqual(parts, [[date(0), end]])
        }
    }

    func testRefusesMoreThan200Years() throws {
        XCTAssertNoThrow(try search([], from: date(0), to: date(200)))
        XCTAssertThrowsError(
            try search([], from: date(0), to: date(201)) { _, _ in XCTFail("searched a refused range") }
        ) {
            XCTAssertTrue($0.localizedDescription.contains("200 years"))
        }
    }

    func testStopsWhenCancelled() async throws {
        let searches = try await Task {
            var searches = 0
            do {
                _ = try search([], from: date(0), to: date(10)) { _, _ in
                    searches += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                XCTFail("searched every part")
            } catch is CancellationError {}
            return searches
        }.value
        XCTAssertEqual(searches, 1)
    }
}

/// Tests how `events_update` changes the dates of an event, with events that are never saved.
final class CalendarEventDateTests: XCTestCase {
    private let store = EKEventStore()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        let components = DateComponents(year: 2026, month: 5, day: day, hour: hour, minute: minute, second: second)
        return Calendar.current.date(from: components)!
    }

    private func event(from start: Date, to end: Date, isAllDay: Bool = false) -> EKEvent {
        let event = EKEvent(eventStore: store)
        event.isAllDay = isAllDay
        event.startDate = start
        event.endDate = end
        return event
    }

    func testAnAllDayEventThatBecomesTimedKeepsTheNewTimes() {
        let event = event(from: date(27, 0), to: date(27, 23, 59, 59), isAllDay: true)
        CalendarService.setDates(of: event, start: date(28, 9), end: date(28, 10), isAllDay: false)
        XCTAssertFalse(event.isAllDay)
        XCTAssertEqual(event.startDate, date(28, 9))
        XCTAssertEqual(event.endDate, date(28, 10))
    }

    func testATimedEventThatBecomesAllDayCoversWholeDays() {
        let event = event(from: date(27, 9), to: date(28, 10))
        CalendarService.setDates(of: event, start: nil, end: nil, isAllDay: true)
        XCTAssertTrue(event.isAllDay)
        XCTAssertEqual(event.startDate, date(27, 0))
        XCTAssertEqual(event.endDate, date(28, 23, 59, 59))
    }

    /// EventKit moves the dates of an event in another time zone when the event becomes all-day.
    func testAnEventInAnotherTimeZoneCoversItsOwnDay() throws {
        for identifier in ["America/New_York", "Asia/Tokyo", "Europe/London", "Pacific/Honolulu"] {
            let event = event(from: date(27, 9), to: date(27, 10))
            event.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            CalendarService.setDates(of: event, start: nil, end: nil, isAllDay: true)
            XCTAssertTrue(event.isAllDay)
            XCTAssertEqual(event.startDate, date(27, 0), identifier)
            XCTAssertEqual(event.endDate, date(27, 23, 59, 59), identifier)
        }
    }

    /// EventKit removes or moves the alarms of an event when `isAllDay` changes.
    func testAlarmsStayWhenIsAllDayChanges() {
        let offsets: [TimeInterval] = [-86400, -3600, -600]

        let timed = event(from: date(27, 9), to: date(27, 10))
        timed.alarms = offsets.map { EKAlarm(relativeOffset: $0) }
        CalendarService.setDates(of: timed, start: nil, end: nil, isAllDay: true)
        XCTAssertEqual(timed.alarms?.map(\.relativeOffset).sorted(), offsets)

        let allDay = event(from: date(27, 0), to: date(27, 23, 59, 59), isAllDay: true)
        allDay.alarms = offsets.map { EKAlarm(relativeOffset: $0) }
        CalendarService.setDates(of: allDay, start: date(28, 9), end: date(28, 10), isAllDay: false)
        XCTAssertEqual(allDay.alarms?.map(\.relativeOffset).sorted(), offsets)
    }

    /// `events_create` sets the dates of an event that has none.
    func testANewEventGetsItsDates() {
        let allDay = EKEvent(eventStore: store)
        CalendarService.setDates(of: allDay, start: date(28, 0), end: date(29, 0), isAllDay: true)
        XCTAssertTrue(allDay.isAllDay)
        XCTAssertEqual(allDay.startDate, date(28, 0))
        XCTAssertEqual(allDay.endDate, date(28, 23, 59, 59))

        let timed = EKEvent(eventStore: store)
        CalendarService.setDates(of: timed, start: date(28, 9), end: date(29, 0), isAllDay: nil)
        XCTAssertFalse(timed.isAllDay)
        XCTAssertEqual(timed.startDate, date(28, 9))
        XCTAssertEqual(timed.endDate, date(29, 0))
    }

    func testAnAllDayEventCanEndOnTheDayOfATimedStart() {
        XCTAssertNoThrow(try CalendarService.requireOrder(start: date(27, 9), end: date(27, 0), isAllDay: true))
        XCTAssertThrowsError(try CalendarService.requireOrder(start: date(27, 9), end: date(26, 0), isAllDay: true))
        XCTAssertThrowsError(try CalendarService.requireOrder(start: date(27, 9), end: date(27, 0), isAllDay: false))
    }

    /// An event that ends at midnight doesn't reach into the day that starts then.
    func testAnAllDayEventDoesNotCoverTheDayAfterAMidnightEnd() {
        let evening = event(from: date(27, 20), to: date(28, 0))
        CalendarService.setDates(of: evening, start: nil, end: nil, isAllDay: true)
        XCTAssertEqual(evening.startDate, date(27, 0))
        XCTAssertEqual(evening.endDate, date(27, 23, 59, 59))

        let moved = event(from: date(27, 0), to: date(27, 23, 59, 59), isAllDay: true)
        CalendarService.setDates(of: moved, start: nil, end: date(29, 0), isAllDay: nil)
        XCTAssertEqual(moved.startDate, date(27, 0))
        XCTAssertEqual(moved.endDate, date(28, 23, 59, 59))

        // An event without a length still has its day.
        let moment = event(from: date(27, 0), to: date(27, 0))
        CalendarService.setDates(of: moment, start: nil, end: nil, isAllDay: true)
        XCTAssertEqual(moment.startDate, date(27, 0))
        XCTAssertEqual(moment.endDate, date(27, 23, 59, 59))
    }

    func testAnAllDayEventStaysOnWholeDaysWhenOneEndMoves() {
        let event = event(from: date(27, 0), to: date(27, 23, 59, 59), isAllDay: true)
        CalendarService.setDates(of: event, start: nil, end: date(29, 0), endIsDateOnly: true, isAllDay: nil)
        XCTAssertTrue(event.isAllDay)
        XCTAssertEqual(event.startDate, date(27, 0))
        XCTAssertEqual(event.endDate, date(29, 23, 59, 59))
    }
}
