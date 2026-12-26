import ArgumentParser

/// `imcp mail`
struct MailCommand: ServiceCommand {
    static let serviceName = "Mail"
    static let configuration = CommandConfiguration(
        commandName: "mail",
        abstract: "Search and read mail on this Mac, and start a new message.",
        subcommands: [Mailboxes.self, Search.self, View.self, Compose.self]
    )

    /// The flags that choose between read and unread messages.
    struct ReadFilter: ParsableArguments {
        /// The entries that each command adds to its ``ToolUse``.
        static let properties = ["read": "isRead", "unread": "isRead"]

        enum State: String, EnumerableFlag {
            case read, unread

            static func help(for value: State) -> ArgumentHelp? {
                "Show only \(value.rawValue) messages."
            }
        }

        @Flag var state: State?

        var inputs: [String: (any ToolInput)?] { ["read": state.map { $0 == .read }] }
    }

    struct Mailboxes: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your mailboxes.",
            subcommands: [List.self]
        )

        struct List: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the mailboxes that Mail has on this Mac.",
                discussion: """
                    Examples:
                      imcp mail mailboxes list

                    Each line ends with the identifier that "imcp mail search --mailbox" takes.

                    Tool: mail_mailboxes_list
                    """
            )
            static let uses = [ToolUse("mail_mailboxes_list")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let mailboxes = result["itemListElement"]?.elements else {
                    return GenericText.format(result, style: style)
                }
                return ColumnText.format(
                    mailboxes.map { mailbox in
                        [
                            mailbox["name"]?.scalarText ?? mailbox["url"]?.scalarText ?? "",
                            // Mail doesn't know the address of every account.
                            mailbox["account"]?["email"]?.scalarText ?? mailbox["account"]?["@id"]?.scalarText ?? "",
                            mailbox["@id"]?.scalarText ?? "",
                        ]
                    },
                    cutting: 2,
                    style: style
                )
            }

            static func notes(for result: JSONText) -> [String] {
                ResultNote.empty(result["itemListElement"])
            }
        }
    }

    struct Search: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Search messages by sender, subject, mailbox, and date.",
            discussion: """
                Examples:
                  imcp mail search --sender ann@example.com --unread
                  imcp mail search --subject invoice --start 2026-12-01 --limit 10

                The newest messages come first. A message must match every flag.
                The search covers the mail that is on this Mac, and not the text of messages.
                Each line ends with the identifier that "imcp mail view" takes.

                Tool: mail_messages_search
                """
        )
        static let uses = [
            ToolUse(
                "mail_messages_search",
                [
                    "sender": "sender", "subject": "subject", "mailbox": "mailbox",
                    "start": "start", "end": "end", "limit": "limit", "cursor": "cursor",
                ].merging(ReadFilter.properties) { $1 }
            )
        ]

        @Option(help: "Text in the sender's address.")
        var sender: String?

        @Option(help: "Text in the subject.")
        var subject: String?

        @Option(help: ArgumentHelp("A mailbox's identifier, such as V10:12.", valueName: "id"))
        var mailbox: String?

        @Option(help: ArgumentHelp("The earliest date or time, in ISO 8601.", valueName: "date"))
        var start: String?

        @Option(help: ArgumentHelp("The latest date, or the time to stop before, in ISO 8601.", valueName: "date"))
        var end: String?

        @OptionGroup var read: ReadFilter

        @Option(
            name: [.customShort("L"), .long],
            help: "The most messages to show, from 1 to 100. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "Where to continue, as the last search with the same flags said.")
        var cursor: String?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(
                [
                    "sender": sender, "subject": subject, "mailbox": mailbox,
                    "start": start, "end": end, "limit": limit, "cursor": cursor,
                ].merging(read.inputs) { $1 }
            )
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let messages = result["itemListElement"]?.elements else {
                return GenericText.format(result, style: style)
            }
            return ColumnText.format(
                messages.map { message in
                    let subject = message["subject"]?.scalarText ?? ""
                    return [
                        subject.isEmpty ? "(no subject)" : subject,
                        message["sender"]?["email"]?.scalarText ?? "",
                        message["dateReceived"]?.scalarText.map { LocalTime.text($0) } ?? "",
                        message["isRead"] == .bool(false) ? "unread" : "",
                        message["@id"]?.scalarText ?? "",
                    ]
                },
                cutting: 2,
                style: style
            )
        }

        static func notes(for result: JSONText) -> [String] {
            // The tool explains why a mailbox that Mail hasn't indexed has no results.
            if let index = result["localIndex"], index["indexedMessageCount"]?.scalarText == "0",
                let description = index["description"]?.scalarText
            {
                return [description]
            }
            return ResultNote.empty(result["itemListElement"])
                + ResultNote.nextPage(flag: "--cursor", value: result["nextCursor"])
        }
    }

    struct View: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a message.",
            discussion: """
                Examples:
                  imcp mail view V10:12:3456

                Attachments are listed without their content. With --json, the result has every header.
                A message without plain text is shown as its HTML source.

                Tool: mail_messages_read
                """
        )
        static let uses = [ToolUse("mail_messages_read", ["id": "id"])]
        /// The headers that the text format shows, in order.
        private static let headers = ["from", "to", "cc", "date", "subject"]

        @Argument(help: "The message's identifier, from \"imcp mail search\".")
        var id: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let body = result["text"]?.scalarText else { return GenericText.format(result, style: style) }
            let fields = result["headers"]?.elements ?? []
            var lines = headers.flatMap { header in
                fields.filter { $0["name"]?.scalarText?.lowercased() == header }.map { field in
                    style.bold(TextStyle.singleLine(field["name"]?.scalarText ?? "") + ":") + " "
                        + TextStyle.singleLine(field["value"]?.scalarText ?? "")
                }
            }
            for attachment in result["attachment"]?.elements ?? [] {
                let name = attachment["name"]?.scalarText ?? "(no name)"
                let type = attachment["encodingFormat"]?.scalarText.map { " (\($0))" } ?? ""
                lines.append(style.bold("Attachment:") + " " + TextStyle.singleLine(name + type))
            }
            return (lines + ["", TextStyle.printable(body)]).joined(separator: "\n")
        }
    }

    struct Compose: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open a window with a new message in your email app.",
            discussion: """
                Examples:
                  imcp mail compose --to ann@example.com --subject Lunch --body "At noon?"
                  imcp mail compose --to ann@example.com --to bo@example.com \\
                    --input draft.txt

                This opens a window on the Mac's screen. It doesn't save or send the message.

                Tool: mail_compose
                """
        )
        static let uses = [
            ToolUse(
                "mail_compose",
                ["to": "to", "cc": "cc", "bcc": "bcc", "subject": "subject", "body": "body", "input": "body"]
            )
        ]

        @Option(help: ArgumentHelp("A recipient's address. Repeat it for more.", valueName: "address"))
        var to: [String] = []

        @Option(help: ArgumentHelp("The address of a person to copy. Repeat it for more.", valueName: "address"))
        var cc: [String] = []

        @Option(help: ArgumentHelp("An address to copy without showing it. Repeat it for more.", valueName: "address"))
        var bcc: [String] = []

        @Option(parsing: .unconditional, help: "The subject.")
        var subject: String?

        // The text can start with a dash.
        @Option(parsing: .unconditional, help: "The message, as plain text.")
        var body: String?

        /// A file with the message.
        @OptionGroup var input: InputOptions
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard body == nil || input.path == nil else {
                throw ValidationError("Give the message with --body or --input, not both.")
            }
        }

        func call() throws -> ToolCall {
            // The tool takes each list of addresses as one string.
            func addresses(_ list: [String]) -> String? { list.isEmpty ? nil : list.joined(separator: ",") }
            return Self.use.call([
                "to": addresses(to), "cc": addresses(cc), "bcc": addresses(bcc),
                "subject": subject, "body": try body ?? input.text(),
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let description = result["description"]?.scalarText else {
                return GenericText.format(result, style: style)
            }
            return TextStyle.printable(description)
        }
    }
}
