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
        span: EKSpan = .futureEvents,
        among occurrences: [Occurrence]
    ) -> [Person] {
        CalendarChange.laterPeople(after: event, ofEventWithIdentifier: "series", span: span) { interval in
            occurrences.filter { $0.startDate >= interval.start && $0.startDate <= interval.end }
        }
    }

    func testPeopleInALaterOccurrenceCountForAllFutureEvents() throws {
        let chosen = Occurrence("series", week: 2)
        let occurrences = [
            chosen, Occurrence("series", week: 3), Occurrence("series/RID=4", week: 4, people: [me, ana]),
        ]
        var change = CalendarChange(original: event([]), span: .futureEvents)
        XCTAssertNil(change.confirmationRequest(clientName: nil))
        change.laterPeople = laterPeople(after: chosen, among: occurrences)
        XCTAssertEqual(change.otherPeople, [ana])
        XCTAssertTrue(try lines(change).contains("People: Ana Diaz"))

        XCTAssertEqual(
            laterPeople(after: chosen, span: .thisEvent, among: occurrences),
            [],
            "a change to one occurrence doesn't reach the others"
        )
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

        // The limit of EventKit's searches: someone who is only in a later occurrence than that isn't found.
        let late = Occurrence("series/RID=9", week: 4 * 53, people: [ana])
        XCTAssertEqual(laterPeople(after: chosen, among: [late]), [])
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
            ["Event: Planning", "When: \(when)", "Calendar: Work (iCloud)", "People: Ana Diaz, ben@example.com"]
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

        let change = CalendarChange(original: original, edited: edited, newAlarmCount: 2)
        let request = try XCTUnwrap(change.confirmationRequest(clientName: nil))
        XCTAssertEqual(request.action, "Update Event")
        XCTAssertEqual(request.body, "Line one\nLine two", "the notes are shown as they will be saved")
        XCTAssertEqual(request.details.first?.value, "Planning", "the event is named as the person knows it")
        XCTAssertEqual(
            try lines(change).dropFirst(4),
            [
                "New Title: Budget", "New Calendar: Home (iCloud)", "New Location: None",
                "New URL: https://example.com/budget", "New Availability: Free", "New Alarms: 2",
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
            ("New Notes", { $0.notes = nil }),
            ("New Notes", { $0.notes = "" }),
        ]
        for (label, edit) in edits {
            var change = CalendarChange(original: event([ana]), edited: event([ana]))
            edit(&change.edited!)
            let request = try XCTUnwrap(change.confirmationRequest(clientName: nil))
            XCTAssertEqual(request.details.dropFirst(4).map(\.label), [label])
            XCTAssertNil(request.body, "only new notes are shown in full")
        }
        let same = event([ana])
        XCTAssertEqual(
            try lines(CalendarChange(original: same, edited: same, newAlarmCount: 0)).last,
            "New Alarms: None"
        )
        XCTAssertEqual(try lines(CalendarChange(original: same, edited: same)).last, "Changes: None")
    }

    func testARecurringEventShowsHowFarTheChangeReaches() throws {
        var event = event([ana])
        XCTAssertFalse(try lines(CalendarChange(original: event)).contains { $0.hasPrefix("Applies To") })
        event.isRecurring = true
        XCTAssertEqual(try lines(CalendarChange(original: event)).last, "Applies To: Only this event")
        XCTAssertEqual(
            try lines(CalendarChange(original: event, span: .futureEvents)).last,
            "Applies To: This and all future events"
        )
    }

    func testMissingTextHasAPlaceholder() throws {
        XCTAssertEqual(
            try lines(CalendarChange(original: CalendarChange.Event(title: " \n", people: [ana]))),
            ["Event: Untitled", "When: None", "Calendar: None", "People: Ana Diaz"]
        )
    }

    func testALongListOfPeopleKeepsItsCount() throws {
        let people = (1 ... 40).map {
            Person(
                name: "\($0)" + String(repeating: "x", count: 200),
                url: URL(string: "mailto:\($0)@example.com")!
            )
        }
        let line = try XCTUnwrap(lines(CalendarChange(original: event(people))).last)
        XCTAssertTrue(line.hasPrefix("People: 1xxx"))
        XCTAssertTrue(line.hasSuffix("…, and 30 more"), line)
    }

    func testPeopleWithoutANameShowTheirAddress() {
        XCTAssertEqual(ana.displayName, "Ana Diaz")
        XCTAssertEqual(ben.displayName, "ben@example.com")
        XCTAssertEqual(Person(name: "\u{202E} ", url: ben.url).displayName, "ben@example.com")
        XCTAssertEqual(Person(name: nil, url: URL(string: "urn:uuid:1")!).displayName, "urn:uuid:1")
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
        let changes = [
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
                    try await FakeConfirmer(answer).approve(change) { saved = change.edited }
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
                try await confirmer.approve(change) { isDeleted = true }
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
            try await confirmer.approve(change) { "deleted" }
        }
        XCTAssertEqual(result, "deleted")
        let requests = await confirmer.requests
        XCTAssertEqual(requests, [change.confirmationRequest(clientName: "com.example.client")])
    }

    func testOnlyToolsThatCanReachOtherPeopleAreOpenWorld() {
        let openWorld = CalendarService().tools.filter { $0.annotations.openWorldHint != false }.map(\.name)
        XCTAssertEqual(openWorld, ["events_delete", "events_update"])
    }

    func testAChangeThatInvolvesNoOneElseIsMadeWithoutAsking() async throws {
        let confirmer = FakeConfirmer(.declined)
        let result = try await confirmer.approve(CalendarChange(original: event([me]))) { "deleted" }
        XCTAssertEqual(result, "deleted")
        let requests = await confirmer.requests
        XCTAssertEqual(requests, [])
    }
}
