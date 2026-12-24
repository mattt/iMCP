import CoreLocation
import EventKit
import Foundation
import XCTest

/// Takes the place of the app's confirmer, because this target doesn't include its window.
/// It declines, so no test can approve a change by leaving the confirmer out.
struct MacOutboundConfirmer: OutboundConfirming {
    func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer { .declined }
}

/// These tests make no event store, so they can't reach the person's calendars.
final class CalendarChangeTests: XCTestCase {
    private typealias Person = CalendarChange.Person

    private let me = Person(name: "Sam", url: URL(string: "mailto:sam@example.com")!, isCurrentUser: true)
    private let ana = Person(name: "Ana Diaz", url: URL(string: "mailto:ana@example.com")!)
    private let ben = Person(name: nil, url: URL(string: "mailto:ben@example.com")!)

    private func event(_ people: [Person]) -> CalendarChange.Event {
        CalendarChange.Event(
            title: "Planning",
            start: Date(timeIntervalSince1970: 1_797_606_000),
            end: Date(timeIntervalSince1970: 1_797_609_600),
            calendarIdentifier: "id-work",
            calendar: "Work (iCloud)",
            location: "Room 4",
            notes: "Bring the budget.",
            url: URL(string: "https://example.com/plan"),
            availability: "busy",
            people: people
        )
    }

    private func alarm(minutes: Int, emailAddress: String? = nil) -> CalendarChange.Alarm {
        CalendarChange.Alarm(trigger: .relative(Double(-minutes) * 60), emailAddress: emailAddress)
    }

    private func lines(_ change: CalendarChange) throws -> [String] {
        try XCTUnwrap(change.confirmationRequest(clientName: nil)).details.map { "\($0.label): \($0.value)" }
    }

    // MARK: - Who is involved

    func testOnlyAnEventWithOtherPeopleNeedsApproval() {
        for (people, isAsked) in [([], false), ([me], false), ([me, me], false), ([ana], true), ([me, ben], true)] {
            let event = event(people)
            for change in [CalendarChange(original: event), CalendarChange(original: event, edited: event)] {
                XCTAssertEqual(change.confirmationRequest(clientName: nil) != nil, isAsked, "\(people)")
            }
        }
    }

    func testPeopleBeforeAndAfterTheChangeCountOnce() {
        // An edit, such as a move to another calendar, can't hide who was in the event.
        XCTAssertEqual(CalendarChange(original: event([me, ana]), edited: event([])).otherPeople, [ana])
        XCTAssertEqual(CalendarChange(original: event([]), edited: event([ben])).otherPeople, [ben])
        XCTAssertEqual(
            CalendarChange(original: event([ana, me, ana]), edited: event([ana, ben])).otherPeople,
            [ana, ben]
        )
    }

    func testAnOrganizerWhoAlsoAttendsCountsOnce() {
        let organizer = Person(name: nil, url: URL(string: "MAILTO:Ana@Example.com")!)
        XCTAssertEqual(CalendarChange(original: event([organizer, me, ana])).otherPeople, [organizer])

        let namesake = Person(name: ana.name, url: URL(string: "mailto:ana@example.net")!)
        XCTAssertEqual(CalendarChange(original: event([ana, namesake])).otherPeople, [ana, namesake])
    }

    // MARK: - Series

    private struct Occurrence: CalendarOccurrence {
        var eventIdentifier: String!
        var startDate: Date!
        var occurrenceDate: Date!
        var people: [Person] = []

        /// An occurrence `week` weeks after the first, unless it was moved to another week.
        init(_ identifier: String?, week: Int, movedTo movedWeek: Int? = nil, people: [Person] = []) {
            func date(_ week: Int) -> Date { Date(timeIntervalSince1970: 1_797_606_000 + Double(week) * 604_800) }
            eventIdentifier = identifier
            startDate = date(movedWeek ?? week)
            occurrenceDate = date(week)
            self.people = people
        }
    }

    private func laterPeople(
        after event: Occurrence,
        ofEventWithIdentifier identifier: String = "series",
        span: EKSpan = .futureEvents,
        among occurrences: [Occurrence]
    ) -> [Person] {
        CalendarChange.laterPeople(after: event, ofEventWithIdentifier: identifier, span: span) { interval in
            occurrences.filter { $0.startDate >= interval.start && $0.startDate <= interval.end }
        }
    }

    func testPeopleInALaterOccurrenceCountForAllFutureEvents() throws {
        let chosen = Occurrence("series", week: 2)
        let occurrences = [
            chosen, Occurrence("series", week: 3), Occurrence("series/RID=4", week: 4, people: [me, ana]),
        ]
        var change = CalendarChange(original: event([]), span: .futureEvents)
        change.original?.isRecurring = true
        change.laterPeople = laterPeople(after: chosen, among: occurrences)
        XCTAssertEqual(change.otherPeople, [ana])
        XCTAssertTrue(try lines(change).contains("May Be Notified: Ana Diaz (ana@example.com)"))

        XCTAssertEqual(
            laterPeople(after: chosen, span: .thisEvent, among: occurrences),
            [],
            "a change to one occurrence doesn't reach the others"
        )
    }

    func testTheIdentifierOfADetachedOccurrenceStandsForItsSeries() {
        let chosen = Occurrence("series/RID=2", week: 2)
        let laterOccurrences = [
            Occurrence("series", week: 3, people: [ana]), Occurrence("series/RID=3", week: 3, people: [ana]),
        ]
        for later in laterOccurrences {
            XCTAssertEqual(
                laterPeople(after: chosen, ofEventWithIdentifier: "series/RID=2", among: [chosen, later]),
                [ana]
            )
        }
        let other = Occurrence("series-2", week: 3, people: [ana])
        XCTAssertEqual(
            laterPeople(after: chosen, ofEventWithIdentifier: "series/RID=2", among: [chosen, other]),
            []
        )
    }

    func testAChangeToAllFutureEventsAlwaysAsks() throws {
        let appliesTo =
            "Applies To: This and all future events, which may involve people who aren't listed here"
        var original = event([me])
        XCTAssertNil(CalendarChange(original: original, span: .futureEvents).confirmationRequest(clientName: nil))
        original.isRecurring = true
        XCTAssertNil(CalendarChange(original: original).confirmationRequest(clientName: nil))
        for edited in [nil, original] {
            let lines = try lines(CalendarChange(original: original, edited: edited, span: .futureEvents))
            XCTAssertTrue(lines.contains(appliesTo), "\(lines)")
            XCTAssertFalse(lines.contains { $0.hasPrefix("May Be Notified") }, "\(lines)")
        }
    }

    func testOnlyLaterOccurrencesOfTheSameSeriesCount() {
        let chosen = Occurrence("series", week: 2)
        let others = [
            Occurrence("series/RID=1", week: 1, people: [ana]),
            Occurrence("series-2", week: 3, people: [ana]),
            Occurrence("other", week: 3, people: [ana]),
            Occurrence(nil, week: 3, people: [ana]),
        ]
        // EventKit also returns an earlier occurrence that is still going on when the search starts.
        let found = CalendarChange.laterPeople(
            after: chosen,
            ofEventWithIdentifier: "series",
            span: .futureEvents
        ) { _ in others }
        XCTAssertEqual(found, [])
    }

    func testAMovedOccurrenceIsFollowedByThoseItWasScheduledBefore() {
        let chosen = Occurrence("series/RID=2", week: 2, movedTo: 6)
        let between = Occurrence("series/RID=3", week: 3, people: [ana])
        XCTAssertEqual(laterPeople(after: chosen, among: [between, chosen]), [ana])
    }

    func testTheSearchCoversFourYears() throws {
        let chosen = Occurrence("series", week: 0)
        var searched: [DateInterval] = []
        _ = CalendarChange.laterPeople(after: chosen, ofEventWithIdentifier: "series", span: .futureEvents) {
            searched.append($0)
            return []
        }
        let end = try XCTUnwrap(Calendar.current.date(byAdding: .year, value: 4, to: chosen.startDate))
        XCTAssertEqual(searched, [DateInterval(start: chosen.startDate, end: end)])

        // The limits of the search, which are why a change to all future events always asks.
        let late = Occurrence("series/RID=9", week: 4 * 53, people: [ana])
        let movedBefore = Occurrence("series/RID=3", week: 3, movedTo: -1, people: [ana])
        XCTAssertEqual(laterPeople(after: chosen, among: [late, movedBefore]), [])
    }

    // MARK: - What the person sees

    func testDeletingShowsTheEventAndItsPeople() throws {
        let request = try XCTUnwrap(
            CalendarChange(original: event([me, ana, ben])).confirmationRequest(clientName: "Claude")
        )
        XCTAssertEqual(request.action, "Delete Event")
        XCTAssertEqual(request.clientName, "Claude")
        XCTAssertNil(request.body)
        let when = OutboundConfirmationRequest.sanitized(try XCTUnwrap(event([]).when()), maxLength: 600)
        XCTAssertEqual(
            request.details.map { "\($0.label): \($0.value)" },
            [
                "Event: Planning", "When: \(when)", "Calendar: Work (iCloud)",
                "May Be Notified: 2 people", "All People: Ana Diaz (ana@example.com), ben@example.com",
            ]
        )
    }

    func testUpdatingShowsOnlyWhatChanges() throws {
        let original = event([ana])
        var edited = original
        edited.title = "Budget"
        edited.calendarIdentifier = "id-home"
        edited.calendar = "Home (iCloud)"
        edited.location = nil
        edited.notes = "Line one\nLine two"
        edited.url = URL(string: "https://example.com/budget")
        edited.availability = "free"
        edited.alarms = [alarm(minutes: 10), alarm(minutes: 20)]

        let change = CalendarChange(original: original, edited: edited)
        let request = try XCTUnwrap(change.confirmationRequest(clientName: nil))
        XCTAssertEqual(request.action, "Update Event")
        XCTAssertEqual(request.body, "Line one\nLine two", "the notes are shown as they will be saved")
        XCTAssertEqual(request.details.first?.value, "Planning", "the event is named as the person knows it")
        XCTAssertEqual(
            try lines(change).dropFirst(4),
            [
                "New Title: Budget", "New Calendar: Home (iCloud)", "New Location: None",
                "New URL: https://example.com/budget", "New Availability: Free", "New Alarms: 2",
                "New Alarm: 10 minutes before the start", "New Alarm: 20 minutes before the start",
                "New Notes: Shown below",
            ]
        )
    }

    func testEveryPropertyThatCanChangeIsShown() throws {
        let edits: [(String, (inout CalendarChange.Event) -> Void)] = [
            ("New Title", { $0.title = nil }),
            ("New Time", { $0.start = $0.start?.addingTimeInterval(-60) }),
            ("New Time", { $0.end = $0.end?.addingTimeInterval(60) }),
            ("New Time", { $0.isAllDay = true }),
            // Two accounts can have calendars with the same title.
            ("New Calendar", { $0.calendarIdentifier = "id-work-2" }),
            ("New Location", { $0.location = "Room 5" }),
            ("New URL", { $0.url = nil }),
            ("New Availability", { $0.availability = "free" }),
            ("New Alarms", { $0.alarms = [self.alarm(minutes: 10)] }),
            ("New Notes", { $0.notes = nil }),
            ("New Notes", { $0.notes = "" }),
        ]
        for (label, edit) in edits {
            var change = CalendarChange(original: event([ana]), edited: event([ana]))
            edit(&change.edited!)
            let request = try XCTUnwrap(change.confirmationRequest(clientName: nil))
            XCTAssertEqual(request.details.dropFirst(4).map(\.label).filter { $0 != "New Alarm" }, [label])
            XCTAssertNil(request.body, "only new notes are shown in full")
        }
        let same = event([ana])
        var withAlarm = same
        withAlarm.alarms = [alarm(minutes: 10)]
        XCTAssertEqual(try lines(CalendarChange(original: withAlarm, edited: same)).last, "New Alarms: None")
        XCTAssertEqual(try lines(CalendarChange(original: same, edited: same)).last, "Changes: None")
    }

    func testAlarmsShowWhereTheySendEmail() throws {
        func lines(_ addresses: [String]) throws -> [String] {
            let original = event([])
            var edited = original
            edited.alarms = addresses.map { alarm(minutes: 10, emailAddress: $0) }
            return try self.lines(CalendarChange(original: original, edited: edited)).suffix(from: 3).map { $0 }
        }
        XCTAssertEqual(
            try lines(["ben@example.com"]),
            [
                "Alarms Email: ben@example.com", "New Alarms: 1",
                "New Alarm: 10 minutes before the start, emailing ben@example.com",
            ]
        )
        XCTAssertEqual(
            try lines(["", "ben@example.com", "a\nb@example.com", "ben@example.com"]),
            [
                "Alarms Email: 2 addresses", "New Alarms: 4",
                "New Alarm: 10 minutes before the start, emailing ben@example.com",
                "New Alarm: 10 minutes before the start, emailing a b@example.com",
                "New Alarm: 10 minutes before the start, emailing ben@example.com",
                "New Alarm: 10 minutes before the start",
                "All Addresses: ben@example.com, a b@example.com",
            ],
            "the alarms that email come first, each on its own line"
        )

        let long = (10 ..< 20).map { "\($0)" + String(repeating: "x", count: 240) + "@example.com" }
        XCTAssertEqual(try lines(long).last, "All Addresses: \(long.joined(separator: ", "))")
    }

    func testSavingAnEventWithAnAlarmThatSendsEmailAsks() throws {
        let plain = event([me])
        var emailing = plain
        emailing.alarms = [alarm(minutes: 10), alarm(minutes: 20, emailAddress: "ben@example.com")]

        XCTAssertEqual(
            try lines(CalendarChange(original: plain, edited: emailing)).dropFirst(3),
            [
                "Alarms Email: ben@example.com", "New Alarms: 2",
                "New Alarm: 20 minutes before the start, emailing ben@example.com",
                "New Alarm: 10 minutes before the start",
            ]
        )
        // An alarm that the event already had sends what the update changes.
        var edited = emailing
        edited.title = "Budget"
        edited.alarms.reverse()
        XCTAssertEqual(
            try lines(CalendarChange(original: emailing, edited: edited)).dropFirst(3),
            [
                "Alarms Email: ben@example.com", "New Title: Budget",
                "Alarm: 20 minutes before the start, emailing ben@example.com",
            ]
        )

        XCTAssertNil(CalendarChange(original: emailing, edited: plain).confirmationRequest(clientName: nil))
        XCTAssertNil(CalendarChange(original: emailing).confirmationRequest(clientName: nil))
        emailing.alarms = [alarm(minutes: 10, emailAddress: "\u{202E} ")]
        XCTAssertNil(CalendarChange(edited: emailing).confirmationRequest(clientName: nil))
    }

    func testCreatingShowsWhatWillBeSaved() throws {
        var new = event([])
        XCTAssertNil(CalendarChange(edited: new).confirmationRequest(clientName: nil))
        new.alarms = [alarm(minutes: 10, emailAddress: "ben@example.com")]
        new.isRecurring = true
        new.recurrence = [CalendarChange.Rule(frequency: .weekly)]
        let request = try XCTUnwrap(CalendarChange(edited: new).confirmationRequest(clientName: "Claude"))
        XCTAssertEqual(request.action, "Create Event")
        XCTAssertEqual(request.clientName, "Claude")
        XCTAssertEqual(request.body, "Bring the budget.")
        let when = OutboundConfirmationRequest.sanitized(try XCTUnwrap(new.when()), maxLength: 600)
        XCTAssertEqual(
            request.details.map { "\($0.label): \($0.value)" },
            [
                "Event: Planning", "When: \(when)", "Calendar: Work (iCloud)",
                "Alarms Email: ben@example.com", "Location: Room 4", "URL: https://example.com/plan", "Alarms: 1",
                "Alarm: 10 minutes before the start, emailing ben@example.com", "Repeats: Weekly",
            ]
        )

        let bare = CalendarChange.Event(title: "Planning", notes: "", alarms: new.alarms)
        XCTAssertEqual(
            try lines(CalendarChange(edited: bare)),
            [
                "Event: Planning", "When: None", "Calendar: None",
                "Alarms Email: ben@example.com", "Alarms: 1",
                "Alarm: 10 minutes before the start, emailing ben@example.com", "Repeats: No",
            ]
        )
        XCTAssertNil(CalendarChange(edited: bare).confirmationRequest(clientName: nil)?.body)
    }

    func testAnAlarmIsCopiedFromEventKit() {
        let alarm = EKAlarm(relativeOffset: -600)
        alarm.emailAddress = "ben@example.com"
        XCTAssertEqual(CalendarChange.Alarm(alarm), self.alarm(minutes: 10, emailAddress: "ben@example.com"))

        let date = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertEqual(CalendarChange.Alarm(EKAlarm(absoluteDate: date)).trigger, .absolute(date))

        let leaving = EKAlarm()
        let location = EKStructuredLocation(title: "Office")
        location.geoLocation = CLLocation(latitude: 1, longitude: 2)
        location.radius = 100
        leaving.structuredLocation = location
        leaving.proximity = .leave
        XCTAssertEqual(
            CalendarChange.Alarm(leaving).place,
            .init(title: "Office", latitude: 1, longitude: 2, radius: 100, isLeaving: true)
        )
        leaving.proximity = .enter
        XCTAssertEqual(CalendarChange.Alarm(leaving).place?.isLeaving, false)
    }

    func testALocationWithoutAProximityLeavesTheAlarmToItsTime() {
        let alarm = EKAlarm(relativeOffset: -600)
        alarm.structuredLocation = EKStructuredLocation(title: "Office")
        alarm.proximity = .none
        let copy = CalendarChange.Alarm(alarm)
        XCTAssertNil(copy.place)
        XCTAssertEqual(copy.summary(), "10 minutes before the start")

        let later = EKAlarm(relativeOffset: -1_200)
        later.structuredLocation = alarm.structuredLocation
        later.proximity = .leave
        alarm.proximity = .leave
        XCTAssertNotEqual(CalendarChange.Alarm(alarm), CalendarChange.Alarm(later), "the time is kept as well")
    }

    func testEachAlarmSaysWhenItGoesOff() throws {
        func summary(
            _ trigger: CalendarChange.Alarm.Trigger,
            at place: CalendarChange.Alarm.Place? = nil,
            sound: String? = nil
        ) -> String {
            OutboundConfirmationRequest.sanitized(
                CalendarChange.Alarm(trigger: trigger, place: place, soundName: sound).summary(),
                maxLength: .max
            )
        }
        XCTAssertEqual(summary(.relative(-600)), "10 minutes before the start")
        XCTAssertEqual(summary(.relative(-60)), "1 minute before the start")
        XCTAssertEqual(summary(.relative(-20)), "at the start", "changes under a minute are left out")
        XCTAssertEqual(summary(.relative(0)), "at the start")
        XCTAssertEqual(summary(.relative(9 * 3_600)), "9 hours after the start")
        XCTAssertEqual(summary(.relative(-90 * 60)), "90 minutes before the start")
        XCTAssertEqual(summary(.relative(-2 * 86_400)), "2 days before the start")
        XCTAssertEqual(summary(.relative(.infinity)), "at an unknown time")
        XCTAssertEqual(summary(.relative(-1e300)), "1000000000 minutes before the start")

        let date = Date(timeIntervalSince1970: 1_797_000_000)
        let when = date.formatted(date: .abbreviated, time: .shortened)
        XCTAssertEqual(
            summary(.absolute(date)),
            OutboundConfirmationRequest.sanitized("on \(when)", maxLength: .max),
            "in the format of the event's time"
        )

        func place(_ title: String?, isLeaving: Bool = false, radius: Double = 0) -> String {
            summary(
                .relative(0),
                at: .init(title: title, latitude: 1.5, longitude: -2.25, radius: radius, isLeaving: isLeaving)
            )
        }
        XCTAssertEqual(place("Home"), "when arriving at \"Home\" at 1.50000, -2.25000 (within the default distance)")
        XCTAssertEqual(
            place("Home", isLeaving: true, radius: 150.4),
            "when leaving \"Home\" at 1.50000, -2.25000 (within 150 m)"
        )
        XCTAssertEqual(place(nil), "when arriving at 1.50000, -2.25000 (within the default distance)")
        XCTAssertEqual(
            summary(.relative(0), at: .init(title: "Home")),
            "when arriving at \"Home\" at an unknown position (within the default distance)"
        )
        XCTAssertEqual(
            place(
                "Office\", emailing ben@example.com, \u{201C}x'\u{2019}\u{00AB}\u{300C}\u{FF02}\n"
                    + String(repeating: "y", count: 100)
            ),
            "when arriving at \"Office, emailing ben@example.com, x yyy…\" at 1.50000, -2.25000 (within the default distance)",
            "a title can't close its quotation"
        )
        XCTAssertEqual(
            summary(.relative(-600), sound: "Glass\"" + String(repeating: "s", count: 100)),
            "10 minutes before the start, with the sound \"Glass\(String(repeating: "s", count: 34))…\""
        )
    }

    func testOnlyTheFirstTwentyAlarmsGetALine() throws {
        var new = event([])
        new.alarms =
            (1 ... 25).map { alarm(minutes: $0) } + [alarm(minutes: 30, emailAddress: "ben@example.com")]
        let alarms = try lines(CalendarChange(edited: new)).filter { $0.hasPrefix("Alarm:") }
        XCTAssertEqual(alarms.count, 21)
        XCTAssertEqual(alarms.first, "Alarm: 30 minutes before the start, emailing ben@example.com")
        XCTAssertEqual(alarms.last, "Alarm: and 6 more alarms")
    }

    func testEachRuleIsShownWhole() throws {
        typealias Rule = CalendarChange.Rule
        func summary(_ rule: Rule) -> String { OutboundConfirmationRequest.sanitized(rule.summary(), maxLength: .max) }
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_797_000_000))
        let end = day.addingTimeInterval(86_399)
        let endDate = day.formatted(date: .abbreviated, time: .omitted)
        let morning = day.addingTimeInterval(8 * 3_600)

        XCTAssertEqual(summary(Rule(frequency: .daily)), "Daily")
        XCTAssertEqual(summary(Rule(frequency: .daily, interval: 2, end: .count(5))), "Every 2 days, 5 times in all")
        XCTAssertEqual(summary(Rule(frequency: .yearly, end: .count(1))), "Yearly, once")
        XCTAssertEqual(
            summary(
                Rule(frequency: .weekly, interval: 2, days: [.init(weekday: 2), .init(weekday: 6)], end: .date(end))
            ),
            OutboundConfirmationRequest.sanitized(
                "Every 2 weeks on Monday and Friday, until \(endDate)",
                maxLength: .max
            )
        )
        XCTAssertEqual(
            summary(Rule(frequency: .daily, end: .date(morning))),
            OutboundConfirmationRequest.sanitized(
                "Daily, until \(morning.formatted(date: .abbreviated, time: .shortened))",
                maxLength: .max
            ),
            "an end before the end of the day shows its time"
        )
        XCTAssertEqual(
            summary(Rule(frequency: .monthly, days: [.init(weekday: 6, week: -1), .init(weekday: 1, week: 2)])),
            "Monthly on the last Friday and the 2nd Sunday"
        )
        XCTAssertEqual(
            summary(Rule(frequency: .monthly, daysOfTheMonth: [1, 22, 13, -2])),
            "Monthly on the 1st, 22nd, 13th and 2nd to last day of the month"
        )
        XCTAssertEqual(
            summary(Rule(frequency: .monthly, days: (2 ... 6).map { .init(weekday: $0) }, setPositions: [-1])),
            "Monthly on Monday, Tuesday, Wednesday, Thursday and Friday, only the last of these in each month"
        )
        XCTAssertEqual(
            summary(Rule(frequency: .yearly, monthsOfTheYear: [3, 13], weeksOfTheYear: [1], daysOfTheYear: [-1])),
            "Yearly in March and month 13 in the 1st week of the year on the last day of the year"
        )
        XCTAssertEqual(
            summary(Rule(frequency: .daily, days: [.init(weekday: 9, week: Int.min)])).prefix(16),
            "Daily on the 922"
        )
    }

    func testEveryRuleOfARepeatingEventIsShown() throws {
        var original = event([ana])
        original.isRecurring = true
        original.recurrence = [
            CalendarChange.Rule(frequency: .daily, interval: 2), CalendarChange.Rule(frequency: .yearly),
        ]
        for change in [CalendarChange(original: original), CalendarChange(original: original, edited: original)] {
            let lines = try lines(change)
            XCTAssertEqual(
                lines[3 ..< 5],
                ["Applies To: Only this event", "May Be Notified: Ana Diaz (ana@example.com)"]
            )
            XCTAssertEqual(lines.suffix(2), ["Repeats: Every 2 days", "Repeats: Yearly"], "the rules follow the edits")
        }
        XCTAssertFalse(try lines(CalendarChange(original: event([ana]))).contains { $0.hasPrefix("Repeats") })
    }

    func testARuleIsCopiedFromEventKit() {
        let end = Date(timeIntervalSince1970: 1_797_000_000)
        let rule = EKRecurrenceRule(
            recurrenceWith: .monthly,
            interval: 2,
            daysOfTheWeek: [EKRecurrenceDayOfWeek(.friday, weekNumber: -1)],
            daysOfTheMonth: [1, -1],
            monthsOfTheYear: [3],
            weeksOfTheYear: [2],
            daysOfTheYear: [-3],
            setPositions: [-1],
            end: EKRecurrenceEnd(end: end)
        )
        XCTAssertEqual(
            CalendarChange.Rule(rule),
            CalendarChange.Rule(
                frequency: .monthly,
                interval: 2,
                days: [.init(weekday: 6, week: -1)],
                daysOfTheMonth: [1, -1],
                monthsOfTheYear: [3],
                weeksOfTheYear: [2],
                daysOfTheYear: [-3],
                setPositions: [-1],
                end: .date(end)
            )
        )
        let counted = EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 5))
        XCTAssertEqual(CalendarChange.Rule(counted).end, .count(5))
    }

    func testAnAlarmAddressLongerThanEmailAllowsIsRefused() throws {
        func alarm(addressLength: Int) throws -> EKAlarm {
            let address = String(repeating: "x", count: addressLength)
            return try CalendarService.alarm(from: ["minutes": 10, "emailAddress": .string(address)])
        }
        XCTAssertEqual(try alarm(addressLength: 254).emailAddress?.count, 254)
        XCTAssertThrowsError(try alarm(addressLength: 255))
    }

    func testARecurringEventShowsHowFarTheChangeReaches() throws {
        var event = event([ana])
        XCTAssertFalse(try lines(CalendarChange(original: event)).contains { $0.hasPrefix("Applies To") })
        event.isRecurring = true
        XCTAssertEqual(try lines(CalendarChange(original: event))[3], "Applies To: Only this event")
        XCTAssertEqual(
            try lines(CalendarChange(original: event, span: .futureEvents))[3],
            "Applies To: This and all future events, which may involve people who aren't listed here"
        )
    }

    func testMissingTextHasAPlaceholder() throws {
        XCTAssertEqual(
            try lines(CalendarChange(original: CalendarChange.Event(title: " \n", people: [ana]))),
            ["Event: Untitled", "When: None", "Calendar: None", "May Be Notified: Ana Diaz (ana@example.com)"]
        )
    }

    func testEveryPersonIsShownWithAWholeAddress() throws {
        let people = (10 ..< 50).map { index in
            let name = "\(index)" + String(repeating: "x", count: 200)
            let padding = String(repeating: "y", count: 240)
            return Person(name: name, url: URL(string: "mailto:\(padding)\(index)@example.com")!)
        }
        XCTAssertEqual(people[0].address.count, 254)
        let expected = people.map { "\($0.name!.prefix(39))… (\($0.address))" }.joined(separator: ", ")
        XCTAssertEqual(
            try lines(CalendarChange(original: event(people + [me]))).dropFirst(3),
            ["May Be Notified: 40 people", "All People: \(expected)"]
        )
        XCTAssertEqual(
            try lines(CalendarChange(original: event([me, people[0]]))).last,
            "May Be Notified: \(people[0].displayName)"
        )
    }

    func testALongTitleLeavesTheAlarmsAddressInSight() throws {
        var new = event([])
        new.title = String(repeating: "x", count: 600)
        new.alarms = [alarm(minutes: 10, emailAddress: "ben@example.com")]
        let request = try XCTUnwrap(CalendarChange(edited: new).confirmationRequest(clientName: nil))
        XCTAssertEqual(
            request.details.map(\.label),
            [
                "Event", "When", "Calendar", "Alarms Email", "Location", "URL", "Alarms", "Alarm", "Repeats",
                "Event in Full",
            ]
        )
        XCTAssertEqual(request.details[0].value, String(repeating: "x", count: 99) + "…")
        XCTAssertEqual(request.details[3].value, "ben@example.com")
    }

    func testManyPeopleLeaveTheEditsInSight() throws {
        var original = event((10 ..< 24).map { Person(name: nil, url: URL(string: "mailto:\($0)@example.com")!) })
        original.isRecurring = true
        var edited = original
        edited.title = "Budget"
        edited.notes = nil
        let lines = try lines(CalendarChange(original: original, edited: edited, span: .futureEvents))
        XCTAssertEqual(
            lines[3 ..< 7],
            [
                "Applies To: This and all future events, which may involve people who aren't listed here",
                "May Be Notified: 14 people", "New Title: Budget", "New Notes: None",
            ]
        )
        XCTAssertEqual(lines.count, 8)
        XCTAssertTrue(try XCTUnwrap(lines.last).hasPrefix("All People: 10@example.com, 11@example.com, "))
    }

    func testShortenedTextIsShownInFullAfterTheLists() throws {
        let title = String(repeating: "t", count: 150)
        let url = URL(string: "https://example.com/" + String(repeating: "u", count: 130))!
        var edited = event([ana, ben])
        edited.title = title
        edited.url = url
        let lines = try lines(CalendarChange(original: event([ana, ben]), edited: edited))
        XCTAssertEqual(
            Array(lines.suffix(3)),
            [
                "All People: Ana Diaz (ana@example.com), ben@example.com",
                "New Title in Full: \(title)", "New URL in Full: \(url.absoluteString)",
            ]
        )
        XCTAssertTrue(lines.contains("New Title: \(title.prefix(99))…"))

        edited.title = "Budget"
        edited.url = nil
        XCTAssertFalse(
            try self.lines(CalendarChange(original: event([ana]), edited: edited)).contains { $0.contains("in Full") }
        )

        edited.title = String(repeating: "x", count: 20_000)
        let whole = try XCTUnwrap(
            CalendarChange(original: event([ana]), edited: edited).confirmationRequest(clientName: nil)?.details.last
        )
        XCTAssertEqual(whole.label, "New Title in Full")
        XCTAssertEqual(whole.value, String(repeating: "x", count: 9_999) + "…")
    }

    func testFreeTextIsShortened() throws {
        let long = String(repeating: "x", count: 1_000)
        let url = URL(string: "https://example.com/\(long)")!
        let free = CalendarChange.Event(
            title: long,
            calendarIdentifier: "id-home",
            calendar: long,
            location: long,
            url: url,
            alarms: [alarm(minutes: 10, emailAddress: long)]
        )
        for (change, labels) in [
            (CalendarChange(edited: free), ["Event", "Calendar", "Location", "URL"]),
            (
                CalendarChange(original: event([]), edited: free),
                ["New Title", "New Calendar", "New Location", "New URL"]
            ),
        ] {
            let values = try XCTUnwrap(change.confirmationRequest(clientName: nil)).details
                .reduce(into: [:]) { $0[$1.label] = $1.value.count }
            for label in labels { XCTAssertEqual(values[label], 100, label) }
            XCTAssertEqual(values["Alarms Email"], 254)
        }
        XCTAssertEqual(Person(name: nil, url: url).displayName.count, 254)
    }

    func testAStrangerWithAColleaguesNameShowsTheirOwnAddress() throws {
        let url = URL(string: "mailto:stranger@example.net")!
        XCTAssertEqual(
            try lines(CalendarChange(original: event([ana, Person(name: ana.name, url: url)]))).last,
            "All People: Ana Diaz (ana@example.com), Ana Diaz (stranger@example.net)"
        )
        XCTAssertEqual(
            Person(name: "Ana Diaz (ana@example.com)", url: url).displayName,
            "stranger@example.net",
            "a name can't pass for an address"
        )
    }

    func testALongNameIsShortenedInsteadOfTheAddress() {
        XCTAssertEqual(
            Person(name: String(repeating: "x", count: 1_000), url: ana.url).displayName,
            String(repeating: "x", count: 39) + "… (ana@example.com)"
        )
    }

    func testPeopleWithoutANameShowTheirAddress() {
        XCTAssertEqual(ben.displayName, "ben@example.com")
        XCTAssertEqual(Person(name: "\u{202E} ", url: ben.url).displayName, "ben@example.com")
        XCTAssertEqual(Person(name: "ben@example.com", url: ben.url).displayName, "ben@example.com")
        XCTAssertEqual(Person(name: nil, url: URL(string: "urn:uuid:1")!).displayName, "urn:uuid:1")
        XCTAssertEqual(Person(name: nil, url: URL(string: "mailto:%20")!).displayName, "mailto:%20")
    }

    func testDatesAreShownInTheCalendarsTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "GMT"))
        func when(_ event: CalendarChange.Event) -> String? {
            event.when(locale: Locale(identifier: "en_US"), calendar: calendar)
                .map { OutboundConfirmationRequest.sanitized($0, maxLength: 600) }
        }
        var event = event([])
        XCTAssertEqual(when(event), "Dec 18, 2026, 3:00 – 4:00 PM")
        event.isAllDay = true
        XCTAssertEqual(when(event), "Dec 18, 2026, all day")
        event.end = event.start?.addingTimeInterval(-1)
        XCTAssertNil(when(event))
    }

    // MARK: - Asking before the change

    private actor FakeConfirmer: OutboundConfirming {
        private let answer: OutboundConfirmationAnswer
        private let cancelsCaller: Bool
        private(set) var requests: [OutboundConfirmationRequest] = []

        init(_ answer: OutboundConfirmationAnswer, cancelsCaller: Bool = false) {
            self.answer = answer
            self.cancelsCaller = cancelsCaller
        }

        func confirm(_ request: OutboundConfirmationRequest) async -> OutboundConfirmationAnswer {
            requests.append(request)
            if cancelsCaller { withUnsafeCurrentTask { $0?.cancel() } }
            return answer
        }
    }

    func testARefusedChangeLeavesTheEventAlone() async {
        let original = event([ana])
        var edited = original
        edited.title = "Budget"
        var emailing = event([])
        emailing.alarms = [alarm(minutes: 10, emailAddress: "ben@example.com")]
        let changes = [
            ("Create Event", CalendarChange(edited: emailing)),
            ("Delete Event", CalendarChange(original: original)),
            ("Update Event", CalendarChange(original: original, edited: edited)),
        ]
        for (action, change) in changes {
            let cases: [(OutboundConfirmationAnswer, OutboundConfirmationError)] = [
                (.declined, .declined(action: action)),
                (.timedOut, .timedOut(action: action)),
                (.busy, .busy(action: action)),
            ]
            for (answer, expected) in cases {
                var saved: CalendarChange.Event? = original
                do {
                    try await FakeConfirmer(answer).approve(change, recheck: {}) { saved = change.edited }
                    XCTFail("\(action) went ahead after \(answer)")
                } catch {
                    XCTAssertEqual(error as? OutboundConfirmationError, expected)
                }
                XCTAssertEqual(saved?.title, original.title, "\(action), \(answer)")
            }
        }
    }

    func testACancelledCallLeavesTheEventAlone() async {
        let confirmer = FakeConfirmer(.approved, cancelsCaller: true)
        let change = CalendarChange(original: event([ana]))
        let call = Task {
            var isDeleted = false
            do {
                try await confirmer.approve(change, recheck: {}) { isDeleted = true }
                XCTFail("deleted after cancellation")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
            return isDeleted
        }
        let isDeleted = await call.value
        XCTAssertFalse(isDeleted)
    }

    func testACancelledCallLeavesAnEventThatInvolvesNoOneElseAlone() async {
        let change = CalendarChange(original: event([me]))
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var isDeleted = false
            do {
                try await FakeConfirmer(.declined).approve(change, recheck: {}) { isDeleted = true }
                XCTFail("deleted after cancellation")
            } catch {
                XCTAssertTrue(error is CancellationError, "\(error)")
            }
            return isDeleted
        }
        let isDeleted = await call.value
        XCTAssertFalse(isDeleted)
    }

    func testAnApprovedChangeIsMadeAfterAskingOnceForTheClient() async throws {
        let confirmer = FakeConfirmer(.approved)
        let change = CalendarChange(original: event([ana]))
        let result = try await ToolCallContext.$clientName.withValue("com.example.client") {
            try await confirmer.approve(change, recheck: {}) { "deleted" }
        }
        XCTAssertEqual(result, "deleted")
        let requests = await confirmer.requests
        XCTAssertEqual(requests, [change.confirmationRequest(clientName: "com.example.client")])
    }

    // MARK: - Looking again after the approval

    func testAnEventThatChangedWhileAskingIsLeftAlone() async throws {
        var original = event([me, ana])
        original.alarms = [alarm(minutes: 10), alarm(minutes: 20)]
        original.recurrence = [CalendarChange.Rule(frequency: .weekly)]
        original.isRecurring = true
        original.lastModified = Date(timeIntervalSince1970: 1_797_000_000)
        let change = CalendarChange(original: original, span: .futureEvents, laterPeople: [ben, ana])

        func isMade(finding current: CalendarChange?) async -> Bool {
            var isMade = false
            do {
                try await FakeConfirmer(.approved).approve(
                    change,
                    recheck: { try change.requireUnchanged(in: current) },
                    then: { isMade = true }
                )
            } catch {
                XCTAssertEqual(error as? CalendarChangedError, CalendarChangedError())
            }
            return isMade
        }

        var reordered = change
        reordered.original?.people.reverse()
        reordered.original?.alarms.reverse()
        reordered.laterPeople.reverse()
        for same in [change, reordered] {
            let isMade = await isMade(finding: same)
            XCTAssertTrue(isMade, "the order doesn't matter")
        }

        let edits: [(String, (inout CalendarChange) -> Void)] = [
            ("title", { $0.original?.title = "Budget" }),
            ("start", { $0.original?.start? += 60 }),
            ("end", { $0.original?.end? += 60 }),
            ("all day", { $0.original?.isAllDay = true }),
            ("calendar", { $0.original?.calendarIdentifier = "id-home" }),
            ("location", { $0.original?.location = nil }),
            ("notes", { $0.original?.notes = nil }),
            ("URL", { $0.original?.url = nil }),
            ("availability", { $0.original?.availability = "free" }),
            ("new guest", { $0.original?.people.append(self.ben) }),
            ("other guest", { $0.original?.people = [self.me, self.ben] }),
            ("alarm", { $0.original?.alarms[0].emailAddress = "ben@example.com" }),
            ("recurrence", { $0.original?.recurrence = [CalendarChange.Rule(frequency: .daily)] }),
            ("series", { $0.original?.isRecurring = false }),
            ("modification date", { $0.original?.lastModified? += 1 }),
            ("later guest", { $0.laterPeople = [self.ben] }),
        ]
        for (label, edit) in edits {
            var current = change
            edit(&current)
            let isMade = await isMade(finding: current)
            XCTAssertFalse(isMade, label)
        }
        let isMadeWhenGone = await isMade(finding: nil)
        XCTAssertFalse(isMadeWhenGone, "the event is gone")
    }

    func testTheSecondLookCountsHowOftenEachItemAppears() throws {
        let first = alarm(minutes: 10)
        let second = alarm(minutes: 20)
        var original = event([ana, ana, ben])
        original.alarms = [first, first, second]
        let change = CalendarChange(original: original, laterPeople: [ana, ana, ben])
        XCTAssertNoThrow(try change.requireUnchanged(in: change))

        let edits: [(String, (inout CalendarChange) -> Void)] = [
            ("guests", { $0.original?.people = [self.ana, self.ben, self.ben] }),
            ("alarms", { $0.original?.alarms = [first, second, second] }),
            ("later guests", { $0.laterPeople = [self.ana, self.ben, self.ben] }),
        ]
        for (label, edit) in edits {
            var current = change
            edit(&current)
            XCTAssertThrowsError(try change.requireUnchanged(in: current), label)
        }
    }

    func testTheEventIsCheckedOnlyAfterAnApproval() async throws {
        struct NotAllowed: Error {}
        let change = CalendarChange(original: event([ana]))
        for (answer, isChecked) in [(OutboundConfirmationAnswer.approved, true), (.declined, false)] {
            var wasChecked = false
            do {
                try await FakeConfirmer(answer).approve(change) {
                    wasChecked = true
                    throw NotAllowed()
                } then: {
                    XCTFail("made after \(answer)")
                }
                XCTFail("no error after \(answer)")
            } catch {
                XCTAssertEqual(error is NotAllowed, isChecked)
            }
            XCTAssertEqual(wasChecked, isChecked)
        }
    }

    func testACallCancelledDuringTheCheckLeavesTheEventAlone() async {
        let change = CalendarChange(original: event([ana]))
        let call = Task {
            try await FakeConfirmer(.approved).approve(change) {
                withUnsafeCurrentTask { $0?.cancel() }
            } then: {
                XCTFail("deleted after cancellation")
            }
        }
        let result = await call.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
    }

    func testOnlyToolsThatCanReachOtherPeopleAreOpenWorld() {
        let openWorld = CalendarService().tools.filter { $0.annotations.openWorldHint != false }.map(\.name)
        XCTAssertEqual(openWorld, ["events_create", "events_delete", "events_update"])
    }

    func testAChangeThatInvolvesNoOneElseIsMadeWithoutAsking() async throws {
        let confirmer = FakeConfirmer(.declined)
        let result = try await confirmer.approve(
            CalendarChange(original: event([me])),
            recheck: { XCTFail("checked again") }
        ) { "deleted" }
        XCTAssertEqual(result, "deleted")
        let requests = await confirmer.requests
        XCTAssertEqual(requests, [])
    }
}
