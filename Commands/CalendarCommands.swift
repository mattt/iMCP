import ArgumentParser
import Foundation
import MCP

/// `imcp calendar`
struct CalendarCommand: ServiceCommand {
    static let serviceName = "Calendar"
    static let configuration = CommandConfiguration(
        commandName: "calendar",
        abstract: "List calendars, and list and change events.",
        subcommands: [List.self, Events.self]
    )

    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the calendars that you share with iMCP.",
            discussion: """
                Examples:
                  imcp calendar list
                  imcp calendar list --json | jq -r '.[] | select(.isEditable) | .title'

                Tool: calendars_list
                """
        )
        static let uses = [ToolUse("calendars_list")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let calendars = result.elements else { return GenericText.format(result, style: style) }
            let rows = calendars.map { calendar in
                OrganizerText.Row(
                    name: calendar["title"]?.scalarText ?? "",
                    details: [
                        calendar["source"]?.scalarText,
                        access[calendar["writeAccess"]?.scalarText ?? ""],
                    ],
                    id: calendar["identifier"]?.scalarText
                )
            }
            return OrganizerText.list(rows, style: style)
        }

        /// What `writeAccess` says, unless every event can change.
        private static let access = ["readOnly": "read-only", "createdByIMCP": "only events from iMCP"]
    }

    /// `imcp calendar events`
    struct Events: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and change events.",
            subcommands: [List.self, Create.self, Edit.self, Delete.self]
        )

        enum Status: String, CaseIterable, ExpressibleByArgument, ToolInput {
            case none, tentative, confirmed, canceled
            var toolValue: Value? { .string(rawValue) }
        }

        enum Availability: String, CaseIterable, ExpressibleByArgument, ToolInput {
            case busy, free, tentative, unavailable
            var toolValue: Value? { .string(rawValue) }
        }

        /// Which occurrences of a recurring event a change applies to.
        enum Span: String, CaseIterable, ExpressibleByArgument, ToolInput {
            case thisEvent, futureEvents
            var toolValue: Value? { .string(rawValue) }
        }
    }
}

// MARK: - Events

extension CalendarCommand.Events {
    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List events in a range of dates, the next week by default.",
            discussion: """
                Examples:
                  imcp calendar events list
                  imcp calendar events list --start 2026-12-26 --end 2026-12-31
                  imcp calendar events list --calendar Work --calendar Home --query standup

                Dates are ISO 8601, in local time when they have no time zone.

                Tool: events_fetch
                """
        )
        static let uses = [
            ToolUse(
                "events_fetch",
                [
                    "start": "start",
                    "end": "end",
                    "calendar": "calendars",
                    "query": "query",
                    "include-all-day": "includeAllDay",
                    "status": "status",
                    "availability": "availability",
                    "has-alarms": "hasAlarms",
                    "recurring": "isRecurring",
                ]
            )
        ]

        @Option(
            help: ArgumentHelp(
                "The start of the range. The default is now, or the day of --end when that has no time.",
                valueName: "date"
            )
        )
        var start: String?

        @Option(
            help: ArgumentHelp(
                "The end of the range. A date without a time includes that day, and without --start, the list has only that day. The default is a week after the start, or a day when the start has no time.",
                valueName: "date"
            )
        )
        var end: String?

        @Option(help: ArgumentHelp("Only events in this calendar. Repeat the flag for more.", valueName: "title"))
        var calendar: [String] = []

        @Option(
            parsing: .unconditional,
            help: ArgumentHelp("Only events with this text in the title or location.", valueName: "text")
        )
        var query: String?

        @Flag(inversion: .prefixedNo, help: "Include events that last all day. They are included by default.")
        var includeAllDay: Bool?

        @Option(help: "Only events with this status.")
        var status: Status?

        @Option(help: "Only events that show you with this availability.")
        var availability: Availability?

        @Flag(inversion: .prefixedNo, help: "Only events with alarms, or only events without them.")
        var hasAlarms: Bool?

        @Flag(inversion: .prefixedNo, help: "Only events that repeat, or only events that don't.")
        var recurring: Bool?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "start": start,
                "end": end,
                "calendar": calendar,
                "query": query,
                "include-all-day": includeAllDay,
                "status": status,
                "availability": availability,
                "has-alarms": hasAlarms,
                "recurring": recurring,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let events = GenericText.listElements(of: result) else {
                return GenericText.format(result, style: style)
            }
            let rows = events.map { event in
                OrganizerText.Row(
                    name: event["name"]?.scalarText ?? "",
                    when: EventText.time(of: event),
                    details: [
                        event["calendar"]?.scalarText,
                        event["location"]?.scalarText,
                        event["eventStatus"]?.scalarText == "EventCancelled" ? "canceled" : nil,
                    ],
                    id: event["@id"]?.scalarText
                )
            }
            return OrganizerText.list(rows, style: style)
        }
    }

    /// The flags that `create` and `edit` share.
    struct Fields: ParsableArguments {
        /// The entries that each command adds to its ``ToolUse``.
        static let properties = [
            "calendar": "calendar",
            "calendar-identifier": "calendarIdentifier",
            "location": "location",
            "notes": "notes",
            "url": "url",
            "all-day": "isAllDay",
            "availability": "availability",
            "alarm": "alarms",
            "input": "alarms",
        ]

        @Option(help: ArgumentHelp("The title of the event's calendar.", valueName: "title"))
        var calendar: String?

        @Option(
            help: ArgumentHelp(
                "The identifier of the event's calendar, when two calendars have the same title.",
                valueName: "id"
            )
        )
        var calendarIdentifier: String?

        @Option(parsing: .unconditional, help: "Where the event is.")
        var location: String?

        @Option(parsing: .unconditional, help: "The event's notes.")
        var notes: String?

        @Option(help: "A URL for the event.")
        var url: String?

        @Flag(inversion: .prefixedNo, help: "Whether the event lasts all day.")
        var allDay: Bool?

        @Option(help: "How the event shows your time.")
        var availability: Availability?

        @Option(
            parsing: .unconditionalSingleValue,
            help: ArgumentHelp(
                "Add an alarm this many minutes before the start. Repeat the flag for more.",
                valueName: "minutes"
            )
        )
        var alarm: [Int] = []

        @OptionGroup var input: InputOptions

        func validate() throws {
            guard alarm.isEmpty || input.path == nil else {
                throw ValidationError("Give alarms with --alarm or --input, not both.")
            }
        }

        /// - Parameter clears: Whether an empty string clears a property.
        func inputs(clears: Bool) throws -> [String: (any ToolInput)?] {
            func text(_ value: String?) -> Value? { clears ? OrganizerInput.clearable(value) : value?.toolValue }
            return [
                "calendar": calendar,
                "calendar-identifier": calendarIdentifier,
                "location": text(location),
                "notes": text(notes),
                "url": text(url),
                "all-day": allDay,
                "availability": availability,
                "alarm": alarm.map { Value.object(["type": "relative", "minutes": .int($0)]) },
                "input": try OrganizerInput.alarms(input),
            ]
        }
    }

    struct Create: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create an event.",
            discussion: """
                Examples:
                  imcp calendar events create --title Lunch --start 2026-12-28T12:00 --end 2026-12-28T13:00
                  imcp calendar events create --title Standup --start 2026-12-28T09:00 --end 2026-12-28T09:15 \\
                    --recurrence "weekly mon,wed,fri" --alarm 10
                  imcp calendar events create --title Trip --start 2026-12-28 --end 2026-12-30 --all-day

                This command adds to your calendar.
                Dates are ISO 8601, in local time when they have no time zone.
                For other kinds of alarms, --input reads a JSON array, such as
                [{"type": "absolute", "datetime": "2026-12-28T08:00"}].

                Tool: events_create
                """
        )
        static let uses = [
            ToolUse(
                "events_create",
                Fields.properties.merging(
                    ["title": "title", "start": "start", "end": "end", "recurrence": "recurrence"]
                ) { $1 }
            )
        ]

        @Option(parsing: .unconditional, help: "The event's title.")
        var title: String

        @Option(help: ArgumentHelp("When the event starts.", valueName: "date"))
        var start: String

        @Option(help: ArgumentHelp("When the event ends.", valueName: "date"))
        var end: String

        @Option(
            help: ArgumentHelp(
                "How the event repeats, such as \"daily x2\", \"weekly mon,fri\", or \"monthly last-fri\", or a JSON object with a frequency and an end.",
                valueName: "rule"
            )
        )
        var recurrence: String?

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func call() throws -> ToolCall {
            let own: [String: (any ToolInput)?] = [
                "title": title,
                "start": start,
                "end": end,
                "recurrence": try recurrence.map(OrganizerInput.recurrence),
            ]
            return Self.use.call(try fields.inputs(clears: false).merging(own) { $1 })
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            EventText.details(of: result, style: style)
        }
    }

    struct Edit: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change an event.",
            discussion: """
                Examples:
                  imcp calendar events edit <id> --title "Team lunch" --location ""
                  imcp calendar events edit <id> --start 2026-12-28T13:00 --end 2026-12-28T14:00
                  imcp calendar events edit <id> --occurrence 2026-12-30T09:00 --span futureEvents --no-alarms

                This command changes your calendar. Properties without a flag stay as they are.
                An empty title, location, notes, or url clears it, and alarms replace the event's alarms.
                Give both --start and --end to move an event and keep its length.
                Dates are ISO 8601, in local time when they have no time zone.

                Tool: events_update
                """
        )
        static let uses = [
            ToolUse(
                "events_update",
                Fields.properties.merging(
                    [
                        "id": "identifier",
                        "title": "title",
                        "start": "start",
                        "end": "end",
                        "occurrence": "occurrence",
                        "span": "span",
                        "no-alarms": "alarms",
                    ]
                ) { $1 }
            )
        ]

        @Argument(help: "The event's identifier, from \"imcp calendar events list\".")
        var id: String

        @Option(parsing: .unconditional, help: "The event's new title.")
        var title: String?

        @Option(help: ArgumentHelp("When the event starts.", valueName: "date"))
        var start: String?

        @Option(help: ArgumentHelp("When the event ends.", valueName: "date"))
        var end: String?

        @Option(
            help: ArgumentHelp(
                "When the occurrence to change starts now. An event that repeats needs it.",
                valueName: "date"
            )
        )
        var occurrence: String?

        @Option(help: "Which occurrences to change. The default is thisEvent.")
        var span: Span?

        @Flag(help: "Remove the event's alarms.")
        var noAlarms = false

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard !noAlarms || (fields.alarm.isEmpty && fields.input.path == nil) else {
                throw ValidationError("--no-alarms can't be used with --alarm or --input.")
            }
        }

        func call() throws -> ToolCall {
            let own: [String: (any ToolInput)?] = [
                "id": id,
                "title": OrganizerInput.clearable(title),
                "start": start,
                "end": end,
                "occurrence": occurrence,
                "span": span,
                "no-alarms": OrganizerInput.null(if: noAlarms),
            ]
            return try OrganizerInput.requiringChange(
                Self.use.call(try fields.inputs(clears: true).merging(own) { $1 }),
                besides: ["identifier", "occurrence", "span"]
            )
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            EventText.details(of: result, style: style)
        }
    }

    struct Delete: ConfirmedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete an event.",
            discussion: """
                Examples:
                  imcp calendar events delete <id>
                  imcp calendar events delete <id> --start 2026-12-30T09:00 --span futureEvents --yes

                This command deletes from your calendar. It asks first, and needs --yes without a terminal.

                Tool: events_delete
                """
        )
        static let uses = [
            ToolUse("events_delete", ["id": "identifier", "start": "start", "span": "span"])
        ]

        @Argument(help: "The event's identifier, from \"imcp calendar events list\".")
        var id: String

        @Option(
            help: ArgumentHelp(
                "When the occurrence to delete starts. An event that repeats needs it.",
                valueName: "date"
            )
        )
        var start: String?

        @Option(help: "Which occurrences to delete. The default is thisEvent.")
        var span: Span?

        @OptionGroup var confirmation: ConfirmationOptions
        @OptionGroup var output: OutputOptions

        var question: String {
            let occurrence = start.map { " that starts \($0)" } ?? ""
            let later = span == .futureEvents ? " and every later occurrence" : ""
            return "Delete the event \"\(id)\"\(occurrence)\(later)?"
        }

        func call() -> ToolCall {
            Self.use.call(["id": id, "start": start, "span": span])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            result["deleted"] == .bool(true)
                ? "Deleted \(TextStyle.singleLine(result["identifier"]?.scalarText ?? ""))"
                : GenericText.format(result, style: style)
        }
    }
}

// MARK: - Text

/// The text format of an event.
enum EventText {
    /// Returns when the event is, such as `2026-12-26 10:00-10:30`, in local time.
    static func time(of event: JSONText, timeZone: TimeZone = .current) -> String? {
        guard let startText = event["startDate"]?.scalarText else { return nil }
        let start = OrganizerText.dayAndTime(startText, timeZone: timeZone)
        let end = event["endDate"]?.scalarText.map { OrganizerText.dayAndTime($0, timeZone: timeZone) }
        if event["isAllDay"] == .bool(true) {
            guard let end, end.day != start.day else { return start.day }
            return "\(start.day) to \(end.day)"
        }
        let startLine = [start.day, start.time].compactMap { $0 }.joined(separator: " ")
        guard let end, end != start else { return startLine }
        if end.day == start.day, let time = end.time { return "\(startLine)-\(time)" }
        return "\(startLine) to \([end.day, end.time].compactMap { $0 }.joined(separator: " "))"
    }

    /// Returns one event as `key: value` lines, with its title and time first.
    static func details(of event: JSONText, style: TextStyle) -> String {
        OrganizerText.object(
            event,
            first: [
                ("title", event["name"]?.scalarText),
                ("when", time(of: event)),
                ("calendar", event["calendar"]?.scalarText),
                ("id", event["@id"]?.scalarText),
            ],
            shown: ["name", "startDate", "endDate", "isAllDay", "calendar", "@id"],
            style: style
        )
    }
}
