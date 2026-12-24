import EventKit
import Foundation

/// A change to a calendar event, as the person sees it before approving it.
///
/// The server of a calendar can tell the people in an event about a change to it,
/// such as by sending them a cancellation,
/// so a change to an event that involves other people needs the person's approval.
/// So does saving an event with an alarm that sends email,
/// because iMCP can't tell whose address it has.
/// A change to all future events of a recurring event always needs it,
/// because EventKit can't list everyone in the series.
///
/// The values are copied from EventKit rather than read from it,
/// because an event's participants can't be made outside EventKit, as tests need to.
struct CalendarChange {
    /// The length of the longest address that email allows.
    static let maxAddressLength = 254

    /// An attendee or the organizer of an event.
    struct Person: Hashable {
        var name: String?
        /// Usually a `mailto:` URL.
        var url: URL
        var isCurrentUser = false
    }

    /// An alarm, by the values that EventKit stores, so that a change of the Mac's time zone doesn't change it.
    struct Alarm: Hashable {
        enum Trigger: Hashable {
            /// Seconds after the start of the event, or before it when negative.
            case relative(TimeInterval)
            case absolute(Date)
        }

        /// A place whose geofence sets off the alarm instead of its time.
        struct Place: Hashable {
            var title: String?
            var latitude: Double?
            var longitude: Double?
            var radius: Double = 0
            var isLeaving = false
        }

        var trigger: Trigger
        var place: Place?
        var emailAddress: String?
        var soundName: String?
    }

    /// A recurrence rule, by the values that EventKit stores.
    struct Rule: Hashable {
        struct Day: Hashable {
            /// 1 for Sunday through 7 for Saturday, as in `EKWeekday`.
            var weekday: Int
            /// Which of these days in the month or year, counting from the end when negative, or 0 for each.
            var week = 0

            fileprivate var name: String { CalendarChange.Rule.name(weekday, in: Rule.weekdayNames, or: "weekday") }
        }

        enum End: Hashable {
            case date(Date)
            case count(Int)
        }

        var frequency: EKRecurrenceFrequency
        var interval = 1
        var days: [Day] = []
        var daysOfTheMonth: [Int] = []
        var monthsOfTheYear: [Int] = []
        var weeksOfTheYear: [Int] = []
        var daysOfTheYear: [Int] = []
        var setPositions: [Int] = []
        var end: End?
    }

    struct Event: Equatable {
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
        var alarms: [Alarm] = []
        var recurrence: [Rule] = []
        var lastModified: Date?
    }

    /// The event before the change, or `nil` when the change creates it.
    var original: Event?
    /// The event after the change, or `nil` when the change deletes it.
    var edited: Event?
    var span: EKSpan = .thisEvent
    /// The people found in the later occurrences that the change also reaches.
    var laterPeople: [Person] = []

    private var reachesLaterOccurrences: Bool { span == .futureEvents && original?.isRecurring == true }

    /// Everyone known to be in the event before or after the change, except the person using iMCP.
    ///
    /// Each address counts once, because an organizer is often an attendee as well.
    var otherPeople: [Person] {
        var seen: Set<String> = []
        return ((original?.people ?? []) + (edited?.people ?? []) + laterPeople)
            .filter { !$0.isCurrentUser && seen.insert($0.address.lowercased()).inserted }
    }

    /// What to ask the person, or `nil` when iMCP knows of no one else that the change can reach.
    func confirmationRequest(clientName: String?) -> OutboundConfirmationRequest? {
        let people = otherPeople
        let addresses = edited?.alarmAddresses ?? []
        guard !people.isEmpty || reachesLaterOccurrences || !addresses.isEmpty, let event = original ?? edited else {
            return nil
        }

        var details = [
            Self.detail("Event", event.title, placeholder: "Untitled"),
            Self.detail("When", event.when()),
            Self.detail("Calendar", event.calendar),
        ]
        if original?.isRecurring == true {
            details.append(
                Self.detail(
                    "Applies To",
                    reachesLaterOccurrences
                        ? "This and all future events, which may involve people who aren't listed here"
                        : "Only this event"
                )
            )
        }
        if !people.isEmpty {
            details.append(
                Self.detail(
                    "May Be Notified",
                    people.count == 1 ? people[0].displayName : "\(people.count) people",
                    maxLength: .max
                )
            )
        }
        if !addresses.isEmpty {
            details.append(
                Self.detail(
                    "Alarms Email",
                    addresses.count == 1 ? addresses[0] : "\(addresses.count) addresses",
                    maxLength: .max
                )
            )
        }
        if let edited {
            details += original.map { Self.edits(from: $0, to: edited) } ?? Self.properties(of: edited)
            // An alarm that emails sends what the change saves, even when the change leaves the alarm alone.
            if let original, edited.hasSameAlarms(as: original) {
                details += Self.lines(for: edited.alarms.filter(\.sendsEmail), label: "Alarm")
            }
        }
        // The tools don't change how an event repeats, so the rules are the same before and after the change.
        // An event can have many, so they follow the edits.
        details += event.recurrence.map { Self.detail("Repeats", $0.summary()) }
        if original == nil, event.recurrence.isEmpty {
            details.append(Self.detail("Repeats", "No"))
        }
        // The lists go last, because they can be long enough to push the other lines out of sight.
        if people.count > 1 {
            details.append(
                Self.detail("All People", people.map(\.displayName).joined(separator: ", "), maxLength: .max)
            )
        }
        if addresses.count > 1 {
            details.append(Self.detail("All Addresses", addresses.joined(separator: ", "), maxLength: .max))
        }
        return OutboundConfirmationRequest(
            action: edited == nil ? "Delete Event" : original == nil ? "Create Event" : "Update Event",
            clientName: clientName,
            // The whole text of each shortened line follows the lists, because it is what will be saved.
            details: details.map(\.short) + details.compactMap(\.whole),
            body: edited?.notes == original?.notes || edited?.notes?.isEmpty == true ? nil : edited?.notes
        )
    }

    /// Throws unless `current`, a later look at the same event and its series, finds what this change describes.
    func requireUnchanged(in current: CalendarChange?) throws {
        guard let original, let current, let event = current.original,
            original.isSame(as: event),
            Self.haveSameElements(laterPeople, current.laterPeople)
        else { throw CalendarChangedError() }
    }

    /// Whether the lists differ at most in their order, because EventKit doesn't promise one.
    fileprivate static func haveSameElements<Element: Hashable>(_ first: [Element], _ second: [Element]) -> Bool {
        func counts(_ elements: [Element]) -> [Element: Int] {
            elements.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        }
        return counts(first) == counts(second)
    }

    /// What creating `event` sets besides its title, time, and calendar.
    private static func properties(of event: Event) -> [Line] {
        var properties: [Line] = []
        if let location = event.location {
            properties.append(detail("Location", location))
        }
        if let url = event.url {
            properties.append(detail("URL", url.absoluteString))
        }
        properties.append(detail("Alarms", "\(event.alarms.count)"))
        properties += lines(for: event.alarms, label: "Alarm")
        return properties
    }

    private static func edits(from original: Event, to edited: Event) -> [Line] {
        var edits: [Line] = []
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
        if !edited.hasSameAlarms(as: original) {
            edits.append(Self.detail("New Alarms", edited.alarms.isEmpty ? nil : "\(edited.alarms.count)"))
            edits += Self.lines(for: edited.alarms, label: "New Alarm")
        }
        // The notes go last because their text is in the box below the details.
        if edited.notes != original.notes {
            edits.append(Self.detail("New Notes", edited.notes?.isEmpty == false ? "Shown below" : nil))
        }
        return edits.isEmpty ? [Self.detail("Changes", nil)] : edits
    }

    /// The most alarms that get a line each.
    /// Every address that the others email is still in the lines about addresses.
    private static let maxAlarmLines = 20

    /// A line for each alarm, with the alarms that email first, so that the limit leaves out none of them.
    private static func lines(for alarms: [Alarm], label: String) -> [Line] {
        let alarms = alarms.filter(\.sendsEmail) + alarms.filter { !$0.sendsEmail }
        var lines = alarms.prefix(maxAlarmLines).map { detail(label, $0.summary(), maxLength: .max) }
        if alarms.count > maxAlarmLines {
            lines.append(detail(label, "and \(alarms.count - maxAlarmLines) more alarms"))
        }
        return lines
    }

    /// A line of the request, and the whole value when the line has to be shortened.
    private struct Line {
        /// Short enough that text that a client or an invitation chooses can't push the other lines out of sight.
        let short: OutboundConfirmationRequest.Detail
        let whole: OutboundConfirmationRequest.Detail?
    }

    /// The longest value shown whole, because a longer one stops the window from responding for a while.
    private static let maxWholeLength = 10_000

    private static func detail(
        _ label: String,
        _ value: String?,
        placeholder: String = "None",
        maxLength: Int = 100
    ) -> Line {
        let short = OutboundConfirmationRequest.Detail(label: label, value: value ?? "", maxLength: maxLength)
        guard !short.value.isEmpty else { return Line(short: .init(label: label, value: placeholder), whole: nil) }
        guard maxLength < maxWholeLength else { return Line(short: short, whole: nil) }
        let whole = OutboundConfirmationRequest.Detail(
            label: "\(label) in Full",
            value: value ?? "",
            maxLength: maxWholeLength
        )
        return Line(short: short, whole: whole.value == short.value ? nil : whole)
    }
}

/// An event that changed or was deleted while the person was asked about it. Nothing was done.
struct CalendarChangedError: LocalizedError, CustomStringConvertible, Equatable {
    var description: String {
        "The event changed while the confirmation was open in iMCP. Nothing was done. Fetch the event and try again."
    }

    var errorDescription: String? { description }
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
    ///
    /// `recheck` runs between the approval and `perform`.
    /// It throws if what the person approved has changed or isn't allowed anymore.
    func approve<T>(
        _ change: CalendarChange,
        recheck: () async throws -> Void,
        then perform: () async throws -> T
    ) async throws -> T {
        guard let request = change.confirmationRequest(clientName: ToolCallContext.clientName) else {
            try Task.checkCancellation()
            return try await perform()
        }
        return try await approve(request) {
            try await recheck()
            try Task.checkCancellation()
            return try await perform()
        }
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

    /// The name, shortened when it's long, and the address, whole unless it's longer than email allows.
    ///
    /// Whoever sends an invitation chooses the names in it, so a name alone doesn't say who someone is.
    /// A name with an "@" is left out, because it repeats the address or passes for another one.
    var displayName: String {
        let name = OutboundConfirmationRequest.sanitized(name ?? "", maxLength: 40)
        let address = OutboundConfirmationRequest.sanitized(address, maxLength: CalendarChange.maxAddressLength)
        return name.isEmpty || name.contains("@") ? address : "\(name) (\(address))"
    }
}

extension CalendarChange.Alarm {
    init(_ alarm: EKAlarm) {
        // EventKit uses the location only when the proximity is set.
        let location = alarm.proximity == .none ? nil : alarm.structuredLocation
        self.init(
            trigger: alarm.absoluteDate.map(Trigger.absolute) ?? .relative(alarm.relativeOffset),
            place: location.map {
                Place(
                    title: $0.title,
                    latitude: $0.geoLocation?.coordinate.latitude,
                    longitude: $0.geoLocation?.coordinate.longitude,
                    radius: $0.radius,
                    isLeaving: alarm.proximity == .leave
                )
            },
            emailAddress: alarm.emailAddress,
            soundName: alarm.soundName
        )
    }
}

extension CalendarChange.Alarm {
    /// The address that the alarm emails, or an empty string.
    fileprivate var address: String {
        OutboundConfirmationRequest.sanitized(emailAddress ?? "", maxLength: CalendarChange.maxAddressLength)
    }

    fileprivate var sendsEmail: Bool { !address.isEmpty }

    /// When the alarm goes off, and what it does then.
    func summary(locale: Locale = .current, calendar: Calendar = .current) -> String {
        var parts = [time(locale: locale, calendar: calendar)]
        if sendsEmail {
            parts.append("emailing \(address)")
        }
        let sound = Self.quoted(soundName)
        if !sound.isEmpty {
            parts.append("with the sound \"\(sound)\"")
        }
        return parts.joined(separator: ", ")
    }

    private func time(locale: Locale, calendar: Calendar) -> String {
        // A client can give any place any name, so where it is follows the name.
        if let place {
            let name = Self.quoted(place.title)
            var position = "an unknown position"
            if let latitude = place.latitude, let longitude = place.longitude {
                position = String(format: "%.5f, %.5f", latitude, longitude)
            }
            let radius = place.radius > 0 ? String(format: "%.0f m", place.radius) : "the default distance"
            return "when \(place.isLeaving ? "leaving" : "arriving at") \(name.isEmpty ? "" : "\"\(name)\" at ")"
                + "\(position) (within \(radius))"
        }
        switch trigger {
        case .relative(let offset):
            guard offset.isFinite else { return "at an unknown time" }
            let minutes = Int(min((abs(offset) / 60).rounded(), 1_000_000_000))
            guard minutes > 0 else { return "at the start" }
            let (count, unit) =
                minutes % 1_440 == 0
                ? (minutes / 1_440, "day") : minutes % 60 == 0 ? (minutes / 60, "hour") : (minutes, "minute")
            return "\(count) \(unit)\(count == 1 ? "" : "s") \(offset < 0 ? "before" : "after") the start"
        case .absolute(let date):
            return "on \(CalendarChange.Event.formatted(date, withTime: true, locale: locale, calendar: calendar))"
        }
    }

    /// Text that a client chooses, short and without quotation marks,
    /// so that it can't close its quotation and pass for more of the line.
    private static func quoted(_ text: String?) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: (text ?? "").unicodeScalars.filter { !$0.properties.isQuotationMark })
        return OutboundConfirmationRequest.sanitized(String(scalars), maxLength: 40)
    }
}

extension CalendarChange.Rule {
    /// The whole rule, such as "Every 2 weeks on Monday and Friday, until Jan 31, 2027".
    func summary(locale: Locale = .current, calendar: Calendar = .current) -> String {
        let units: [EKRecurrenceFrequency: (adverb: String, unit: String)] = [
            .daily: ("Daily", "day"), .weekly: ("Weekly", "week"), .monthly: ("Monthly", "month"),
            .yearly: ("Yearly", "year"),
        ]
        let (adverb, unit) = units[frequency] ?? ("Every period", "period")
        var text = interval == 1 ? adverb : "Every \(interval) \(unit)s"
        if !days.isEmpty {
            text += " on " + Self.list(days.map { $0.week == 0 ? $0.name : "the \(Self.ordinal($0.week)) \($0.name)" })
        }
        if !daysOfTheMonth.isEmpty {
            text += " on the \(Self.list(daysOfTheMonth.map(Self.ordinal))) day of the month"
        }
        if !monthsOfTheYear.isEmpty {
            text += " in " + Self.list(monthsOfTheYear.map { Self.name($0, in: Self.monthNames, or: "month") })
        }
        if !weeksOfTheYear.isEmpty {
            text += " in the \(Self.list(weeksOfTheYear.map(Self.ordinal))) week of the year"
        }
        if !daysOfTheYear.isEmpty {
            text += " on the \(Self.list(daysOfTheYear.map(Self.ordinal))) day of the year"
        }
        if !setPositions.isEmpty {
            text += ", only the \(Self.list(setPositions.map(Self.ordinal))) of these in each \(unit)"
        }
        switch end {
        case nil: break
        case .date(let date):
            // A rule that ends at the end of a day reads as ending with that day.
            let time = calendar.dateComponents([.hour, .minute], from: date)
            let withTime = time.hour != 23 || time.minute != 59
            text +=
                ", until \(CalendarChange.Event.formatted(date, withTime: withTime, locale: locale, calendar: calendar))"
        case .count(1): text += ", once"
        case .count(let count): text += ", \(count) times in all"
        }
        return text
    }

    private static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    private static let monthNames = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
        "November", "December",
    ]

    /// The name of the `number`th item, counting from 1, or a description of the number when there is none.
    fileprivate static func name(_ number: Int, in names: [String], or noun: String) -> String {
        names.indices.contains(number - 1) ? names[number - 1] : "\(noun) \(number)"
    }

    /// "1st", "22nd", or, counting from the end, "last" and "2nd to last".
    private static func ordinal(_ number: Int) -> String {
        guard number >= 0 else { return number == -1 ? "last" : "\(ordinal(magnitude: number.magnitude)) to last" }
        return ordinal(magnitude: number.magnitude)
    }

    private static func ordinal(magnitude: UInt) -> String {
        let suffix =
            (11 ... 13).contains(magnitude % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][magnitude % 10] ?? "th"
        return "\(magnitude)\(suffix)"
    }

    private static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    init(_ rule: EKRecurrenceRule) {
        func numbers(_ numbers: [NSNumber]?) -> [Int] { (numbers ?? []).map(\.intValue) }
        self.init(
            frequency: rule.frequency,
            interval: rule.interval,
            days: (rule.daysOfTheWeek ?? []).map { Day(weekday: $0.dayOfTheWeek.rawValue, week: $0.weekNumber) },
            daysOfTheMonth: numbers(rule.daysOfTheMonth),
            monthsOfTheYear: numbers(rule.monthsOfTheYear),
            weeksOfTheYear: numbers(rule.weeksOfTheYear),
            daysOfTheYear: numbers(rule.daysOfTheYear),
            setPositions: numbers(rule.setPositions),
            end: rule.recurrenceEnd.map { $0.endDate.map(End.date) ?? .count($0.occurrenceCount) }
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
            people: event.people,
            alarms: (event.alarms ?? []).map(CalendarChange.Alarm.init),
            recurrence: (event.recurrenceRules ?? []).map(CalendarChange.Rule.init),
            lastModified: event.lastModifiedDate
        )
    }

    /// Where the alarms send email, with each address once.
    var alarmAddresses: [String] {
        alarms.map(\.address).reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
    }

    fileprivate func hasSameAlarms(as other: Self) -> Bool {
        CalendarChange.haveSameElements(alarms, other.alarms)
    }

    fileprivate func isSame(as other: Self) -> Bool {
        guard CalendarChange.haveSameElements(people, other.people), hasSameAlarms(as: other),
            CalendarChange.haveSameElements(recurrence, other.recurrence)
        else { return false }
        var other = other
        other.people = people
        other.alarms = alarms
        other.recurrence = recurrence
        return self == other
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

    /// Formats a date in the style of the event's time.
    fileprivate static func formatted(_ date: Date, withTime: Bool, locale: Locale, calendar: Calendar) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .abbreviated,
                time: withTime ? .shortened : .omitted,
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
        )
    }
}
