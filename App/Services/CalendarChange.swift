import EventKit
import Foundation

/// A change to a calendar event, as the person sees it before approving it.
///
/// The server of a calendar can tell the people in an event about a change to it,
/// such as by sending them a cancellation,
/// so a change to an event that involves other people needs the person's approval.
///
/// The values are copied from EventKit rather than read from it,
/// because an event's participants can't be made outside EventKit, as tests need to.
struct CalendarChange {
    /// An attendee or the organizer of an event.
    struct Person: Hashable {
        var name: String?
        /// The participant's address, which is usually a `mailto:` URL.
        var url: URL
        var isCurrentUser = false
    }

    /// An event before or after the change.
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

    /// The event before the change.
    var original: Event
    /// The event after the change, or `nil` when the change deletes it.
    var edited: Event?
    /// How many alarms replace the event's alarms, or `nil` when the change leaves them alone.
    var newAlarmCount: Int?
    var span: EKSpan = .thisEvent

    /// Everyone the event involves before or after the change, except the person using iMCP.
    var otherPeople: [Person] {
        var seen: Set<Person> = []
        return (original.people + (edited?.people ?? []))
            .filter { !$0.isCurrentUser && seen.insert($0).inserted }
    }

    /// What to ask the person, or `nil` when the event involves no one else.
    func confirmationRequest(clientName: String?) -> OutboundConfirmationRequest? {
        let people = otherPeople
        guard !people.isEmpty else { return nil }

        var details = [
            Self.detail("Event", original.title, placeholder: "Untitled"),
            Self.detail("When", original.when()),
            Self.detail("Calendar", original.calendar),
            Self.detail("People", Self.list(people)),
        ]
        if original.isRecurring {
            details.append(
                Self.detail("Applies To", span == .futureEvents ? "This and all future events" : "Only this event")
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

    /// A line for each property that the change sets to a different value.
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
            edits.append(Self.detail("New Alarms", newAlarmCount == 0 ? nil : "\(newAlarmCount)"))
        }
        // The notes go last because their text is in the box below the details.
        if edited.notes != original.notes {
            edits.append(Self.detail("New Notes", edited.notes?.isEmpty == false ? "Shown below" : nil))
        }
        return edits
    }

    /// Returns a line that shows `placeholder` when `value` has no visible text.
    private static func detail(
        _ label: String,
        _ value: String?,
        placeholder: String = "None"
    ) -> OutboundConfirmationRequest.Detail {
        let detail = OutboundConfirmationRequest.Detail(label: label, value: value ?? "")
        return detail.value.isEmpty ? .init(label: label, value: placeholder) : detail
    }

    /// Names the first people and counts the rest, so that shortening a long list can't hide how many there are.
    private static func list(_ people: [Person]) -> String {
        let shown = people.prefix(10).map(\.displayName).joined(separator: ", ")
        return people.count > 10 ? "\(shown), and \(people.count - 10) more" : shown
    }
}

extension OutboundConfirming {
    /// Runs `perform` after the person approves `change`, or right away when its event involves no one else.
    ///
    /// Call it as the last step before saving or removing the event, after anything that could fail on its own.
    func approve<T>(_ change: CalendarChange, then perform: () async throws -> T) async throws -> T {
        guard let request = change.confirmationRequest(clientName: ToolCallContext.clientName) else {
            return try await perform()
        }
        return try await approve(request, then: perform)
    }
}

extension CalendarChange.Person {
    init(_ participant: EKParticipant) {
        self.init(name: participant.name, url: participant.url, isCurrentUser: participant.isCurrentUser)
    }

    /// The name, or else the address, on one short line.
    var displayName: String {
        let name = OutboundConfirmationRequest.sanitized(name ?? "", maxLength: 50)
        guard name.isEmpty else { return name }
        let address = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        return OutboundConfirmationRequest.sanitized(
            url.scheme?.lowercased() == "mailto" && !address.isEmpty ? address : url.absoluteString,
            maxLength: 50
        )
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
            people: ([event.organizer] + (event.attendees ?? [])).compactMap { $0.map(CalendarChange.Person.init) }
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
