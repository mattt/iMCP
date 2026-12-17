import EventKit
import Foundation

/// A change to a calendar event, as the person sees it before approving it.
///
/// The server of a calendar can tell the people in an event about a change to it,
/// such as by sending them a cancellation,
/// so a change to an event that involves other people needs the person's approval.
/// A change to all future events of a recurring event always needs it,
/// because EventKit can't list everyone in the series.
///
/// The values are copied from EventKit rather than read from it,
/// because an event's participants can't be made outside EventKit, as tests need to.
struct CalendarChange {
    /// An attendee or the organizer of an event.
    struct Person: Equatable {
        var name: String?
        /// Usually a `mailto:` URL.
        var url: URL
        var isCurrentUser = false
    }

    struct Event {
        var title: String?
        var start: Date?
        var end: Date?
        var isAllDay = false
        var isRecurring = false
        var calendarIdentifier: String?
        /// The title of the calendar and, because two accounts can use the same title, its account.
        var calendar: String?
        var location: String?
        var notes: String?
        var url: URL?
        var availability: String?
        var people: [Person] = []
    }

    var original: Event
    /// The event after the change, or `nil` when the change deletes it.
    var edited: Event?
    /// How many alarms replace the event's alarms, or `nil` when the change leaves them alone.
    var newAlarmCount: Int?
    var newAlarmAddresses: [String] = []
    var span: EKSpan = .thisEvent
    /// The people found in the later occurrences that the change also reaches.
    var laterPeople: [Person] = []

    private var reachesLaterOccurrences: Bool { span == .futureEvents && original.isRecurring }

    /// Everyone known to be in the event before or after the change, except the person using iMCP.
    ///
    /// Each address counts once, because an organizer is often an attendee as well.
    var otherPeople: [Person] {
        var seen: Set<String> = []
        return (original.people + (edited?.people ?? []) + laterPeople)
            .filter { !$0.isCurrentUser && seen.insert($0.address.lowercased()).inserted }
    }

    /// What to ask the person, or `nil` when iMCP knows of no one else that the change can reach.
    func confirmationRequest(clientName: String?) -> OutboundConfirmationRequest? {
        let people = otherPeople
        guard !people.isEmpty || reachesLaterOccurrences else { return nil }

        var details = [
            Self.detail("Event", original.title, placeholder: "Untitled"),
            Self.detail("When", original.when()),
            Self.detail("Calendar", original.calendar),
        ]
        if !people.isEmpty {
            details.append(Self.detail("May Be Notified", Self.list(people.map(\.displayName))))
        }
        if original.isRecurring {
            details.append(
                Self.detail(
                    "Applies To",
                    reachesLaterOccurrences
                        ? "This and all future events, which may involve people who aren't listed here"
                        : "Only this event"
                )
            )
        }
        guard let edited else {
            return OutboundConfirmationRequest(action: "Delete Event", clientName: clientName, details: details)
        }

        let edits = edits(to: edited)
        details += edits.isEmpty ? [Self.detail("Changes", nil)] : edits
        return OutboundConfirmationRequest(
            action: "Update Event",
            clientName: clientName,
            details: details,
            body: edited.notes == original.notes || edited.notes?.isEmpty == true ? nil : edited.notes
        )
    }

    private func edits(to edited: Event) -> [OutboundConfirmationRequest.Detail] {
        var edits: [OutboundConfirmationRequest.Detail] = []
        if edited.title != original.title {
            edits.append(Self.detail("New Title", edited.title))
        }
        if edited.start != original.start || edited.end != original.end || edited.isAllDay != original.isAllDay {
            edits.append(Self.detail("New Time", edited.when()))
        }
        if edited.calendarIdentifier != original.calendarIdentifier {
            edits.append(Self.detail("New Calendar", edited.calendar))
        }
        if edited.location != original.location {
            edits.append(Self.detail("New Location", edited.location))
        }
        if edited.url != original.url {
            edits.append(Self.detail("New URL", edited.url?.absoluteString))
        }
        if edited.availability != original.availability {
            edits.append(Self.detail("New Availability", edited.availability?.capitalized))
        }
        if let newAlarmCount {
            edits.append(Self.detail("New Alarms", newAlarmCount == 0 ? nil : alarms(count: newAlarmCount)))
        }
        // The notes go last because their text is in the box below the details.
        if edited.notes != original.notes {
            edits.append(Self.detail("New Notes", edited.notes?.isEmpty == false ? "Shown below" : nil))
        }
        return edits
    }

    private func alarms(count: Int) -> String {
        let addresses =
            newAlarmAddresses
            .map { OutboundConfirmationRequest.sanitized($0, maxLength: .max) }
            .reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
        guard !addresses.isEmpty else { return "\(count)" }
        let prefix = "\(count), sending email to "
        return prefix + Self.list(addresses, maxLength: 600 - prefix.count)
    }

    private static func detail(
        _ label: String,
        _ value: String?,
        placeholder: String = "None"
    ) -> OutboundConfirmationRequest.Detail {
        let detail = OutboundConfirmationRequest.Detail(label: label, value: value ?? "")
        return detail.value.isEmpty ? .init(label: label, value: placeholder) : detail
    }

    /// Lists up to five entries that fit whole, and counts the rest,
    /// so that the 600 characters of a detail can't cut off an address or hide how many there are.
    private static func list(_ entries: [String], maxLength: Int = 600) -> String {
        func line(_ shown: [String]) -> String {
            let others = entries.count - shown.count
            return shown.joined(separator: ", ") + (others > 0 ? ", and \(others) more" : "")
        }
        let shown = entries.reduce(into: [String]()) { shown, entry in
            if shown.count < 5, line(shown + [entry]).count <= maxLength { shown.append(entry) }
        }
        return shown.isEmpty ? "\(entries.count) with an address too long to show" : line(shown)
    }
}

/// What the search for the people in a series reads from an `EKEvent`, so that tests can use their own events.
protocol CalendarOccurrence {
    var eventIdentifier: String! { get }
    var startDate: Date! { get }
    /// When the series scheduled the occurrence, which stays the same when the occurrence is moved.
    var occurrenceDate: Date! { get }
    var people: [CalendarChange.Person] { get }
}

extension CalendarOccurrence {
    /// Whether this is the event with `identifier` or an occurrence of it.
    ///
    /// Detached exceptions from earlier `thisEvent` edits carry `<series-id>/RID=<n>` instead of
    /// the series identifier, so match that prefix as well.
    func isOccurrence(ofEventWithIdentifier identifier: String) -> Bool {
        guard let eventIdentifier else { return false }
        return eventIdentifier == identifier || eventIdentifier.hasPrefix(identifier + "/")
    }
}

extension EKEvent: CalendarOccurrence {
    var people: [CalendarChange.Person] {
        ([organizer] + (attendees ?? [])).compactMap { $0.map(CalendarChange.Person.init) }
    }
}

extension CalendarChange {
    /// The people to name from the occurrences after `event` that a change with `span` also reaches.
    ///
    /// An occurrence that was edited on its own can have people that `event` doesn't.
    /// An empty result doesn't mean that there are none:
    /// EventKit searches at most four years at a time,
    /// so this misses someone who is only in an occurrence that starts later than that,
    /// or only in one that the series scheduled after `event` but that was moved to before it.
    static func laterPeople<Occurrence: CalendarOccurrence>(
        after event: Occurrence,
        ofEventWithIdentifier identifier: String,
        span: EKSpan,
        search: (DateInterval) -> [Occurrence]
    ) -> [Person] {
        // An occurrence that was moved to a later date still comes before those it was scheduled before.
        guard span == .futureEvents,
            let start = [event.startDate, event.occurrenceDate].compactMap({ $0 }).min(),
            let end = Calendar.current.date(byAdding: .year, value: 4, to: start)
        else { return [] }
        // The identifier can be that of a detached occurrence, which would match only itself.
        let seriesIdentifier = identifier.components(separatedBy: "/RID=")[0]
        return search(DateInterval(start: start, end: end))
            .filter { $0.startDate >= start && $0.isOccurrence(ofEventWithIdentifier: seriesIdentifier) }
            .flatMap(\.people)
    }
}

extension OutboundConfirming {
    /// Runs `perform` after the person approves `change`,
    /// or right away when iMCP knows of no one else that it can reach.
    func approve<T>(_ change: CalendarChange, then perform: () async throws -> T) async throws -> T {
        guard let request = change.confirmationRequest(clientName: ToolCallContext.clientName) else {
            try Task.checkCancellation()
            return try await perform()
        }
        return try await approve(request, then: perform)
    }
}

extension CalendarChange.Person {
    init(_ participant: EKParticipant) {
        self.init(name: participant.name, url: participant.url, isCurrentUser: participant.isCurrentUser)
    }

    /// The email address, or the whole URL when it has none.
    var address: String {
        let isEmail = url.scheme?.lowercased() == "mailto"
        let path = isEmail ? URLComponents(url: url, resolvingAgainstBaseURL: false)?.path : nil
        let address = OutboundConfirmationRequest.sanitized(path ?? "", maxLength: .max)
        return address.isEmpty ? url.absoluteString : address
    }

    /// The name, shortened when it's long, and the whole address.
    ///
    /// Whoever sends an invitation chooses the names in it, so a name alone doesn't say who someone is.
    /// A name with an "@" is left out, because it repeats the address or passes for another one.
    var displayName: String {
        let name = OutboundConfirmationRequest.sanitized(name ?? "", maxLength: 40)
        return name.isEmpty || name.contains("@") ? address : "\(name) (\(address))"
    }
}

extension CalendarChange.Event {
    init(_ event: EKEvent) {
        self.init(
            title: event.title,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            isRecurring: event.hasRecurrenceRules || event.isDetached,
            calendarIdentifier: event.calendar?.calendarIdentifier,
            calendar: event.calendar.map { "\($0.title) (\($0.source.title))" },
            location: event.location,
            notes: event.notes,
            url: event.url,
            availability: event.availability.stringValue,
            people: event.people
        )
    }

    /// When the event takes place, or `nil` if its dates are missing or out of order.
    func when(locale: Locale = .current, calendar: Calendar = .current) -> String? {
        guard let start, let end, start <= end else { return nil }
        let dates = (start ..< end).formatted(
            Date.IntervalFormatStyle(
                date: .abbreviated,
                time: isAllDay ? .omitted : .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
        )
        return isAllDay ? "\(dates), all day" : dates
    }
}
