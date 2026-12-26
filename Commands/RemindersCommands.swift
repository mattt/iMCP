import ArgumentParser
import Foundation
import MCP

/// `imcp reminders`
struct RemindersCommand: ServiceCommand {
    static let serviceName = "Reminders"
    static let configuration = CommandConfiguration(
        commandName: "reminders",
        abstract: "List, search, and change reminders and their lists.",
        subcommands: [
            List.self,
            Search.self,
            View.self,
            Create.self,
            Edit.self,
            Complete.self,
            Delete.self,
            Locate.self,
            Lists.self,
        ]
    )
}

// MARK: - Reading

extension RemindersCommand {
    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List reminders.",
            discussion: """
                Examples:
                  imcp reminders list --no-completed
                  imcp reminders list --list Groceries --list Errands --query milk
                  imcp reminders list --today
                  imcp reminders list --upcoming 7

                Without flags, this lists every reminder, completed ones too.
                --today, --overdue, and --upcoming list only incomplete reminders, in order of due date.
                Dates are ISO 8601, in local time when they have no time zone.

                Tools: reminders_fetch, or reminders_today, reminders_overdue, or reminders_upcoming with their flags
                """
        )
        static let fetch = ToolUse(
            "reminders_fetch",
            ["completed": "completed", "start": "start", "end": "end", "list": "lists", "query": "query"]
        )
        static let dueToday = ToolUse("reminders_today", ["include-overdue": "include_overdue"])
        static let late = ToolUse("reminders_overdue")
        static let next = ToolUse("reminders_upcoming", ["upcoming": "days"])
        static let uses = [fetch, dueToday, late, next]

        @Flag(help: "Only reminders due today, and overdue ones.")
        var today = false

        @Flag(inversion: .prefixedNo, help: "With --today, include overdue reminders. They are included by default.")
        var includeOverdue: Bool?

        @Flag(help: "Only overdue reminders.")
        var overdue = false

        @Option(
            help: ArgumentHelp("Only reminders due from today through this many days ahead.", valueName: "days")
        )
        var upcoming: Int?

        @Flag(inversion: .prefixedNo, help: "Only completed reminders, or only incomplete ones.")
        var completed: Bool?

        @Option(
            help: ArgumentHelp(
                "The start of the range of due dates, or of completion dates for completed reminders.",
                valueName: "date"
            )
        )
        var start: String?

        @Option(
            help: ArgumentHelp(
                "The end of the range. A date without a time includes that day.",
                valueName: "date"
            )
        )
        var end: String?

        @Option(help: ArgumentHelp("Only reminders in this list. Repeat the flag for more.", valueName: "title"))
        var list: [String] = []

        @Option(
            parsing: .unconditional,
            help: ArgumentHelp("Only reminders with this text in the title.", valueName: "text")
        )
        var query: String?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            let views = [today, overdue, upcoming != nil].filter { $0 }.count
            guard views <= 1 else {
                throw ValidationError("Give only one of --today, --overdue, and --upcoming.")
            }
            let hasFilter = completed != nil || start != nil || end != nil || !list.isEmpty || query != nil
            guard views == 0 || !hasFilter else {
                throw ValidationError(
                    "--today, --overdue, and --upcoming can't be used with --completed, --start, --end, --list, or --query."
                )
            }
            guard includeOverdue == nil || today else {
                throw ValidationError("--include-overdue and --no-include-overdue need --today.")
            }
        }

        func call() -> ToolCall {
            if today { return Self.dueToday.call(["include-overdue": includeOverdue]) }
            if overdue { return Self.late.call() }
            if let upcoming { return Self.next.call(["upcoming": upcoming]) }
            return Self.fetch.call([
                "completed": completed, "start": start, "end": end, "list": list, "query": query,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.list(result, style: style)
        }
    }

    struct Search: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Search the titles, notes, and URLs of reminders, newest first.",
            discussion: """
                Examples:
                  imcp reminders search milk
                  imcp reminders search "tax return" --include-completed --limit 20 --offset 20

                The search ignores case and accents, and leaves out completed reminders.

                Tool: reminders_search
                """
        )
        static let uses = [
            ToolUse(
                "reminders_search",
                [
                    "query": "query",
                    "include-completed": "include_completed",
                    "list": "list",
                    "list-id": "list_id",
                    "limit": "limit",
                    "offset": "offset",
                ]
            )
        ]

        @Argument(help: "The text to find.")
        var query: String

        @Flag(help: "Search completed reminders too.")
        var includeCompleted = false

        @Option(help: ArgumentHelp("Only reminders in the list with this title.", valueName: "title"))
        var list: String?

        @Option(help: ArgumentHelp("Only reminders in the list with this identifier.", valueName: "id"))
        var listId: String?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most reminders to print, up to 500. The default is 100."
        )
        var limit: Int?

        @Option(help: "How many reminders to skip.")
        var offset: Int?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            try OrganizerInput.validatePage(limit: limit, offset: offset)
        }

        func call() -> ToolCall {
            Self.use.call([
                "query": query,
                "include-completed": includeCompleted ? true : nil,
                "list": list,
                "list-id": listId,
                "limit": limit,
                "offset": offset,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            if result["hasMore"] == .bool(true), let next = result["nextOffset"]?.scalarText {
                let total = result["total"]?.scalarText.map { "\($0) reminders match." } ?? "More reminders match."
                OrganizerText.note("\(total) Use --offset \(next) to see the next ones.")
            }
            return ReminderText.list(result, style: style)
        }
    }

    struct View: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a reminder.",
            discussion: """
                Examples:
                  imcp reminders view <id>

                Tool: reminders_get
                """
        )
        static let uses = [ToolUse("reminders_get", ["id": "identifier"])]

        @Argument(help: "The reminder's identifier, from \"imcp reminders list\".")
        var id: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.details(of: result, style: style)
        }
    }

    struct Locate: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find the place that an address in a location alarm means.",
            discussion: """
                Examples:
                  imcp reminders locate "1 Apple Park Way, Cupertino"

                This command changes nothing. Use it to check an address before you use it in an alarm.

                Tool: reminders_resolve_location
                """
        )
        static let uses = [ToolUse("reminders_resolve_location", ["query": "query"])]

        @Argument(help: "A street address with a town or postal code.")
        var query: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["query": query])
        }
    }
}

// MARK: - Changing

extension RemindersCommand {
    /// The flags that `create` and `edit` share.
    struct Fields: ParsableArguments {
        /// The entries that each command adds to its ``ToolUse``.
        static let properties = [
            "notes": "notes",
            "url": "url",
            "list": "list",
            "start": "start",
            "due": "due",
            "recurrence": "recurrence",
            "priority": "priority",
            "alarm": "alarms",
            "input": "alarms",
        ]

        @Option(parsing: .unconditional, help: "The reminder's notes.")
        var notes: String?

        @Option(help: "A URL for the reminder.")
        var url: String?

        @Option(
            help: ArgumentHelp("The title of the reminder's list, or its identifier.", valueName: "list")
        )
        var list: String?

        @Option(help: ArgumentHelp("When the reminder starts.", valueName: "date"))
        var start: String?

        @Option(
            help: ArgumentHelp(
                "When the reminder is due: a date, such as 2026-12-28, or a date and time, such as \"2026-12-28 09:00\". A reminder due at 00:00 is printed as a date only, except by view and search.",
                valueName: "date"
            )
        )
        var due: String?

        @Option(
            help: ArgumentHelp(
                "How the reminder repeats, such as \"daily x2\", \"weekly mon,fri\", or \"monthly last-fri\", or a JSON object with a frequency and an end.",
                valueName: "rule"
            )
        )
        var recurrence: String?

        @Option(
            help: ArgumentHelp(
                "The priority: none, low, medium, or high, or a number from 0 to 9.",
                valueName: "priority"
            )
        )
        var priority: String?

        @Option(
            help: ArgumentHelp(
                "Add an alarm: a time before the due date, such as 15m, 1h, 1d, or 1w, or a date, such as \"2026-12-28 09:00\". Repeat the flag for more.",
                valueName: "when"
            )
        )
        var alarm: [String] = []

        @OptionGroup var input: InputOptions

        func validate() throws {
            guard alarm.isEmpty || input.path == nil else {
                throw ValidationError("Give alarms with --alarm or --input, not both.")
            }
        }

        func inputs() throws -> [String: (any ToolInput)?] {
            [
                "notes": OrganizerInput.clearable(notes),
                "url": OrganizerInput.clearable(url),
                "list": list,
                "start": OrganizerInput.clearable(start),
                "due": OrganizerInput.clearable(due),
                "recurrence": try recurrence.map { $0.isEmpty ? Value.null : try OrganizerInput.recurrence($0) },
                "priority": priority.map { Int($0).map(Value.int) ?? .string($0) },
                "alarm": alarm,
                "input": try OrganizerInput.alarms(input),
            ]
        }
    }

    struct Create: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a reminder.",
            discussion: """
                Examples:
                  imcp reminders create --title "Buy milk" --list Groceries
                  imcp reminders create --title "Pay rent" --due "2026-12-31 09:00" --recurrence monthly --alarm 1d
                  echo '[{"type": "proximity", "address": "1 Apple Park Way, Cupertino"}]' |
                    imcp reminders create --title "Return the badge" --input -

                This command adds to your reminders. If no list has the title, it uses the default list.
                Dates are in local time when they have no time zone. A reminder that repeats needs --due.
                For other kinds of alarms, --input reads a JSON array.

                Tool: reminders_create
                """
        )
        static let uses = [
            ToolUse("reminders_create", Fields.properties.merging(["title": "title"]) { $1 })
        ]

        @Option(parsing: .unconditional, help: "The reminder's title.")
        var title: String

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func call() throws -> ToolCall {
            Self.use.call(try fields.inputs().merging(["title": title]) { $1 })
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.details(of: result, style: style)
        }
    }

    struct Edit: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change a reminder.",
            discussion: """
                Examples:
                  imcp reminders edit <id> --title "Buy oat milk" --priority high
                  imcp reminders edit <id> --due "" --no-alarms
                  imcp reminders edit <id> --completed --completion-date 2026-12-24

                This command changes your reminders. Properties without a flag stay as they are.
                Empty notes, url, start, due, or recurrence clears it, and alarms replace the reminder's alarms.
                Dates are in local time when they have no time zone.

                Tool: reminders_update
                """
        )
        static let uses = [
            ToolUse(
                "reminders_update",
                Fields.properties.merging(
                    [
                        "id": "identifier",
                        "title": "title",
                        "completed": "completed",
                        "completion-date": "completion_date",
                        "no-alarms": "alarms",
                    ]
                ) { $1 }
            )
        ]

        @Argument(help: "The reminder's identifier, from \"imcp reminders list\".")
        var id: String

        @Option(parsing: .unconditional, help: "The reminder's new title.")
        var title: String?

        @Flag(inversion: .prefixedNo, help: "Whether the reminder is completed.")
        var completed: Bool?

        @Option(
            help: ArgumentHelp(
                "When the reminder was completed. This needs --completed, and a reminder that doesn't repeat.",
                valueName: "date"
            )
        )
        var completionDate: String?

        @Flag(help: "Remove the reminder's alarms.")
        var noAlarms = false

        @OptionGroup var fields: Fields
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard !noAlarms || (fields.alarm.isEmpty && fields.input.path == nil) else {
                throw ValidationError("--no-alarms can't be used with --alarm or --input.")
            }
            guard completionDate == nil || completed == true else {
                throw ValidationError("--completion-date needs --completed.")
            }
        }

        func call() throws -> ToolCall {
            let own: [String: (any ToolInput)?] = [
                "id": id,
                "title": title,
                "completed": completed,
                "completion-date": completionDate,
                "no-alarms": OrganizerInput.null(if: noAlarms),
            ]
            return try OrganizerInput.requiringChange(
                Self.use.call(try fields.inputs().merging(own) { $1 }),
                besides: ["identifier"]
            )
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.details(of: result, style: style)
        }
    }

    struct Complete: ReminderBatchCommand {
        static let configuration = CommandConfiguration(
            abstract: "Complete reminders.",
            discussion: """
                Examples:
                  imcp reminders complete <id>
                  imcp reminders complete <id> <id> --completion-date 2026-12-24
                  imcp reminders complete <id> --no-completed

                This command changes your reminders, up to 50 at a time.
                A reminder that repeats moves to its next date.
                The command fails if any reminder may not have changed, and prints what happened to each one.

                Tool: reminders_complete
                """
        )
        static let uses = [
            ToolUse(
                "reminders_complete",
                ["id": "identifiers", "completed": "completed", "completion-date": "completion_date"]
            )
        ]

        @Argument(help: "The reminders' identifiers, from \"imcp reminders list\".")
        var id: [String]

        @Flag(inversion: .prefixedNo, help: "Complete the reminders, or mark them as incomplete.")
        var completed: Bool?

        @Option(
            help: ArgumentHelp(
                "When the reminders were completed. This needs reminders that don't repeat.",
                valueName: "date"
            )
        )
        var completionDate: String?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            try ReminderBatch.validate(id)
            guard completionDate == nil || completed != false else {
                throw ValidationError("--completion-date can't be used with --no-completed.")
            }
        }

        func call() -> ToolCall {
            Self.use.call(["id": id, "completed": completed, "completion-date": completionDate])
        }
    }

    struct Delete: ReminderBatchCommand, ConfirmedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete reminders.",
            discussion: """
                Examples:
                  imcp reminders delete <id>
                  imcp reminders delete <id> <id> --yes

                This command deletes your reminders, up to 50 at a time.
                It asks first, and needs --yes without a terminal.
                The command fails if any reminder wasn't deleted, and prints what happened to each one.

                Tools: reminders_delete for one reminder, reminders_delete_batch for several
                """
        )
        static let one = ToolUse("reminders_delete", ["id": "identifier"])
        static let several = ToolUse("reminders_delete_batch", ["id": "identifiers"])
        static let uses = [one, several]

        @Argument(help: "The reminders' identifiers, from \"imcp reminders list\".")
        var id: [String]

        @OptionGroup var confirmation: ConfirmationOptions
        @OptionGroup var output: OutputOptions

        func validate() throws {
            try ReminderBatch.validate(id)
        }

        /// The identifiers without repeats, in the order given.
        private var unique: [String] {
            var seen: Set<String> = []
            return id.filter { seen.insert($0).inserted }
        }

        var question: String {
            unique.count == 1 ? "Delete the reminder \"\(unique[0])\"?" : "Delete \(unique.count) reminders?"
        }

        func call() -> ToolCall {
            unique.count == 1 ? Self.one.call(["id": unique[0]]) : Self.several.call(["id": unique])
        }
    }
}

// MARK: - Batches

/// A command that changes several reminders, whose result says what happened to each one.
///
/// The tool's result isn't an error when some of the reminders fail, so the command exits with a failure itself.
protocol ReminderBatchCommand: ToolCommand {}

extension ReminderBatchCommand {
    func run() throws {
        let call = try call()
        try reportingFailures { environment in
            if let command = self as? any ConfirmedToolCommand {
                try command.confirm(environment)
            }
            let result = try ToolSession(environment: environment).call(call)
            try result.throwIfError()
            try environment.printResult(result, asJSON: output.json, text: Self.text)
            if let value = try? JSONText(parsing: result.text), let message = ReminderBatch.failure(in: value) {
                throw CommandFailure(code: .failure, message: message)
            }
        }
    }

    static func text(for result: JSONText, style: TextStyle) -> String {
        ReminderBatch.text(for: result, style: style)
    }
}

enum ReminderBatch {
    static func validate(_ identifiers: [String]) throws {
        guard identifiers.count <= 50 else {
            throw ValidationError("Give at most 50 identifiers.")
        }
    }

    /// Returns a message if some of the reminders didn't change as asked.
    static func failure(in result: JSONText) -> String? {
        guard let status = result["status"]?.scalarText, status != "completed" else { return nil }
        let results = result["results"]?.elements ?? []
        let failures = results.filter { !["succeeded", "unchanged"].contains($0["status"]?.scalarText) }
        return "\(failures.count) of \(results.count) reminders failed, were skipped, or may not have changed."
    }

    static func text(for result: JSONText, style: TextStyle) -> String {
        if result["deleted"] == .bool(true) {
            return "Deleted \(TextStyle.singleLine(result["identifier"]?.scalarText ?? ""))"
        }
        guard let results = result["results"]?.elements else { return GenericText.format(result, style: style) }
        let verbs = ["complete": "completed", "uncomplete": "marked as incomplete", "delete": "deleted"]
        let verb = result["operation"]?.scalarText.flatMap { verbs[$0] }
        // The message matters more than a neat table, so nothing is cut.
        return results.map { item in
            let status = item["status"]?.scalarText ?? ""
            let parts = [
                item["title"]?.scalarText,
                status == "succeeded" ? verb ?? status : status,
                item["message"]?.scalarText,
                item["identifier"]?.scalarText,
            ]
            return parts.compactMap { $0.map(TextStyle.singleLine) }.filter { !$0.isEmpty }.joined(separator: "  ")
        }.joined(separator: "\n")
    }
}

// MARK: - Lists

extension RemindersCommand {
    /// `imcp reminders lists`
    struct Lists: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and change the lists of reminders.",
            subcommands: [List.self, View.self, Create.self, Edit.self, Rename.self, Delete.self]
        )

        /// The list that a command uses.
        struct Selector: ParsableArguments {
            /// The entries that each command adds to its ``ToolUse``.
            static let properties = ["id": "identifier", "name": "name"]

            @Argument(help: "The list's identifier, from \"imcp reminders lists list\".")
            var id: String?

            @Option(
                parsing: .unconditional,
                help: ArgumentHelp("The list's title now, in place of its identifier.", valueName: "title")
            )
            var name: String?

            func validate() throws {
                guard (id == nil) != (name == nil) else {
                    throw ValidationError("Give the list's identifier or --name.")
                }
            }

            var inputs: [String: (any ToolInput)?] { ["id": id, "name": name] }
        }
    }
}

extension RemindersCommand.Lists {
    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the lists of reminders.",
            discussion: """
                Examples:
                  imcp reminders lists list

                Tool: reminders_lists
                """
        )
        static let uses = [ToolUse("reminders_lists")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let lists = result.elements else { return GenericText.format(result, style: style) }
            let rows = lists.map { list in
                OrganizerText.Row(
                    name: list["title"]?.scalarText ?? "",
                    details: [
                        list["source"]?.scalarText,
                        list["color"]?.scalarText,
                        list["isEditable"] == .bool(false) ? "read-only" : nil,
                    ],
                    id: list["identifier"]?.scalarText
                )
            }
            return OrganizerText.list(rows, style: style)
        }
    }

    struct View: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a list, and how many reminders it has.",
            discussion: """
                Examples:
                  imcp reminders lists view <id>
                  imcp reminders lists view --name Groceries

                Tool: reminders_lists_get
                """
        )
        static let uses = [ToolUse("reminders_lists_get", Selector.properties)]

        @OptionGroup var selector: Selector
        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(selector.inputs)
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.listDetails(of: result, style: style)
        }
    }

    struct Create: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a list.",
            discussion: """
                Examples:
                  imcp reminders lists create --title Groceries --color green

                This command adds a list to your reminders.

                Tool: reminders_lists_create
                """
        )
        static let uses = [ToolUse("reminders_lists_create", ["title": "title", "color": "color"])]

        @Option(parsing: .unconditional, help: "The list's title.")
        var title: String

        @Option(
            help:
                "The list's color: red, orange, yellow, green, blue, purple, brown, gray, cyan, teal, or #RRGGBB."
        )
        var color: String?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["title": title, "color": color])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.listDetails(of: result, style: style)
        }
    }

    struct Edit: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Change the title or color of a list.",
            discussion: """
                Examples:
                  imcp reminders lists edit <id> --color "#FF8800"
                  imcp reminders lists edit --name Groceries --title Food --color green

                This command changes your list.

                Tool: reminders_lists_update
                """
        )
        static let uses = [
            ToolUse(
                "reminders_lists_update",
                Selector.properties.merging(["title": "title", "color": "color"]) { $1 }
            )
        ]

        @OptionGroup var selector: Selector

        @Option(parsing: .unconditional, help: "The list's new title.")
        var title: String?

        @Option(
            help:
                "The list's new color: red, orange, yellow, green, blue, purple, brown, gray, cyan, teal, or #RRGGBB."
        )
        var color: String?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard title != nil || color != nil else {
                throw ValidationError("Give --title, --color, or both.")
            }
        }

        func call() -> ToolCall {
            Self.use.call(selector.inputs.merging(["title": title, "color": color]) { $1 })
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.listDetails(of: result, style: style)
        }
    }

    struct Rename: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Rename a list.",
            discussion: """
                Examples:
                  imcp reminders lists rename <id> --title Food
                  imcp reminders lists rename --name Groceries --title Food

                This command changes your list.

                Tool: reminders_lists_rename
                """
        )
        static let uses = [
            ToolUse("reminders_lists_rename", Selector.properties.merging(["title": "title"]) { $1 })
        ]

        @OptionGroup var selector: Selector

        @Option(parsing: .unconditional, help: "The list's new title.")
        var title: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(selector.inputs.merging(["title": title]) { $1 })
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderText.listDetails(of: result, style: style)
        }
    }

    struct Delete: ConfirmedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete a list and every reminder in it.",
            discussion: """
                Examples:
                  imcp reminders lists delete <id>
                  imcp reminders lists delete --name Groceries --yes

                This command deletes the list and every reminder in it, and you can't undo it.
                It asks first, and needs --yes without a terminal.

                Tool: reminders_lists_delete
                """
        )
        static let uses = [ToolUse("reminders_lists_delete", Selector.properties)]

        @OptionGroup var selector: Selector
        @OptionGroup var confirmation: ConfirmationOptions
        @OptionGroup var output: OutputOptions

        var question: String {
            "Delete the list \"\(selector.id ?? selector.name ?? "")\" and every reminder in it?"
        }

        func call() -> ToolCall {
            Self.use.call(selector.inputs)
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            ReminderBatch.text(for: result, style: style)
        }
    }
}

// MARK: - Text

/// The text format of reminders, which have one set of keys from `reminders_fetch`, `reminders_create`,
/// and `reminders_update`, and another from the other tools.
enum ReminderText {
    /// Returns one line for each reminder.
    static func list(_ result: JSONText, style: TextStyle) -> String {
        guard let reminders = GenericText.listElements(of: result) ?? result["items"]?.elements else {
            return GenericText.format(result, style: style)
        }
        let rows = reminders.map { reminder in
            OrganizerText.Row(
                name: title(of: reminder) ?? "",
                when: due(of: reminder),
                details: [
                    list(of: reminder),
                    priority(of: reminder).map { "\($0) priority" },
                    isCompleted(reminder) ? "completed" : nil,
                ],
                id: identifier(of: reminder)
            )
        }
        return result["items"] == nil
            ? OrganizerText.list(rows, style: style) : OrganizerText.wrappedList(rows, style: style)
    }

    /// Returns one reminder as `key: value` lines, with its title first.
    static func details(of reminder: JSONText, style: TextStyle) -> String {
        OrganizerText.object(
            reminder,
            first: [
                ("title", title(of: reminder)),
                ("due", due(of: reminder)),
                ("list", list(of: reminder)),
                ("priority", priority(of: reminder)),
                ("completed", isCompleted(reminder) ? completion(of: reminder) : "no"),
                ("id", identifier(of: reminder)),
                ("notes", (reminder["description"] ?? reminder["notes"])?.scalarText),
            ],
            shown: [
                "title", "name", "dueDate", "allDay", "scheduledTime", "list", "object", "priority", "priorityValue",
                "completed", "actionStatus", "completedAt", "identifier", "@id", "notes", "description",
            ],
            style: style
        )
    }

    /// Returns one list as `key: value` lines, with its title first.
    static func listDetails(of list: JSONText, style: TextStyle) -> String {
        OrganizerText.object(
            list,
            first: [("title", list["title"]?.scalarText), ("id", list["identifier"]?.scalarText)],
            shown: ["title", "identifier"],
            style: style
        )
    }

    private static func title(of reminder: JSONText) -> String? {
        (reminder["title"] ?? reminder["name"])?.scalarText
    }

    private static func identifier(of reminder: JSONText) -> String? {
        (reminder["identifier"] ?? reminder["@id"])?.scalarText
    }

    private static func list(of reminder: JSONText) -> String? {
        (reminder["list"] ?? reminder["object"]?["name"])?.scalarText
    }

    static func due(of reminder: JSONText, timeZone: TimeZone = .current) -> String? {
        if let due = reminder["dueDate"]?.scalarText { return OrganizerText.date(due, timeZone: timeZone) }
        guard let scheduled = reminder["scheduledTime"]?.scalarText else { return nil }
        let (day, time) = OrganizerText.dayAndTime(scheduled, timeZone: timeZone)
        // `scheduledTime` gives local midnight for a reminder that is due on a day, without a time.
        guard let time, time != "00:00" else { return day }
        return "\(day) \(time)"
    }

    /// Returns the name of a priority other than none.
    private static func priority(of reminder: JSONText) -> String? {
        guard let text = reminder["priority"]?.scalarText, text != "none" else { return nil }
        guard let number = Int(text) else { return text }
        switch number {
        case 0: return nil
        case 1 ... 4: return "high"
        case 5: return "medium"
        default: return "low"
        }
    }

    private static func isCompleted(_ reminder: JSONText) -> Bool {
        reminder["completed"] == .bool(true) || reminder["actionStatus"]?.scalarText == "CompletedAction"
    }

    private static func completion(of reminder: JSONText) -> String {
        reminder["completedAt"]?.scalarText.map { OrganizerText.date($0) } ?? "yes"
    }
}
