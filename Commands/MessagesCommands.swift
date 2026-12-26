import ArgumentParser
import Foundation

/// `imcp messages`
struct MessagesCommand: ServiceCommand {
    static let serviceName = "Messages"
    static let configuration = CommandConfiguration(
        commandName: "messages",
        abstract: "Read your messages and conversations.",
        subcommands: [List.self, Chats.self, Attachment.self]
    )

    struct List: LimitedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List messages, with their text.",
            discussion: """
                Examples:
                  imcp messages list --unread
                  imcp messages list --participant +15551234567 --start 2026-12-01
                  imcp messages list --query dinner --attachments --limit 10
                  imcp messages list --chat-id "iMessage;-;+15551234567"

                --query, --read, and --unread look only at the newest messages that match the other flags,
                50,000 or --limit if that is more. Use --end to look at older ones.

                If iMCP can't read Messages yet, turn on Messages in the iMCP menu to give it access.

                Tool: messages_fetch
                """
        )
        static let uses = [
            ToolUse(
                "messages_fetch",
                [
                    "participant": "participants", "chat-id": "chatId", "start": "start", "end": "end",
                    "query": "query", "limit": "limit", "attachments": "attachments",
                ].merging(MailCommand.ReadFilter.properties) { $1 }
            )
        ]

        @Option(
            help: ArgumentHelp(
                "A person's phone number, such as +15551234567, or email address. Repeat it for more.",
                valueName: "handle"
            )
        )
        var participant: [String] = []

        @Option(help: ArgumentHelp("A conversation's identifier, from \"imcp messages chats list\".", valueName: "id"))
        var chatId: String?

        @Option(help: ArgumentHelp("The earliest date or time, in ISO 8601.", valueName: "date"))
        var start: String?

        @Option(help: ArgumentHelp("The latest date, or the time to stop before, in ISO 8601.", valueName: "date"))
        var end: String?

        @Option(help: "Text in the message.")
        var query: String?

        @OptionGroup var read: MailCommand.ReadFilter

        @Option(
            name: [.customShort("L"), .long],
            help: "The most messages to show. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Flag(help: "List attachments, and include messages that have no text.")
        var attachments = false

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(
                [
                    "participant": participant, "chat-id": chatId, "start": start, "end": end,
                    "query": query, "limit": limit, "attachments": attachments ? true : nil,
                ].merging(read.inputs) { $1 }
            )
        }

        /// Prints each message as a line with its sender, date, and conversation, and then its whole text.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let messages = result["hasPart"]?.elements else { return GenericText.format(result, style: style) }

            // Only the first message of a conversation has the conversation's name and participants.
            var titles: [String: String] = [:]
            return messages.map { message in
                let conversation = message["isPartOf"]
                let id = conversation?["@id"]?.scalarText ?? ""
                if titles[id] == nil { titles[id] = conversation.flatMap(title) }

                let sender = message["sender"]?["@id"]?.scalarText ?? "unknown"
                var details = [message["createdAt"]?.scalarText.map { LocalTime.text($0) } ?? ""]
                // Skip a conversation that says no more than its sender does.
                if let title = titles[id] ?? (id.isEmpty ? nil : id), title != sender { details.append("in \(title)") }
                if sender != "me", message["isRead"] == .bool(false) { details.append("unread") }

                let heading = ([style.bold(TextStyle.singleLine(sender))] + details.map(TextStyle.singleLine))
                    .filter { !$0.isEmpty }.joined(separator: "  ")
                let text = message["text"]?.scalarText ?? ""
                let body = TextStyle.printable(text).split(separator: "\n", omittingEmptySubsequences: false)
                let files = (message["attachment"]?.elements ?? []).map(attachmentLine)
                return ([heading] + (text.isEmpty ? [] : body.map { "  \($0)" }) + files).joined(separator: "\n")
            }.joined(separator: "\n\n")
        }

        static let defaultLimit = 30

        static func count(in result: JSONText) -> Int {
            result["hasPart"]?.elements?.count ?? 0
        }

        static func notes(for result: JSONText) -> [String] {
            ResultNote.empty(result["hasPart"]) + truncationNote(for: result)
        }

        /// Says how far back the search read, if it stopped before the oldest message.
        private static func truncationNote(for result: JSONText) -> [String] {
            guard result["truncated"] == .bool(true) else { return [] }
            guard let end = result["searchedBackTo"]?.scalarText.map(TextStyle.singleLine) else {
                return ["The search covered only the newest messages."]
            }
            return ["The search read back only to \(LocalTime.text(end)). Add --end \(end) to search older messages."]
        }

        private static func attachmentLine(_ attachment: JSONText) -> String {
            let parts = [
                attachment["name"]?.scalarText,
                attachment["encodingFormat"]?.scalarText,
                attachment["contentSize"]?.scalarText.map { "\($0) bytes" },
                attachment["@id"]?.scalarText,
            ]
            return "  Attachment: " + parts.compactMap { $0.map(TextStyle.singleLine) }.joined(separator: "  ")
        }
    }

    /// Returns a conversation's name, or its participants if it has no name.
    private static func title(of conversation: JSONText) -> String? {
        if let name = conversation["name"]?.scalarText { return name }
        let participants = (conversation["participant"]?.elements ?? []).compactMap { $0["@id"]?.scalarText }
        return participants.isEmpty ? nil : participants.joined(separator: ", ")
    }

    struct Chats: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your conversations.",
            subcommands: [List.self]
        )

        struct List: LimitedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List conversations.",
                discussion: """
                    Examples:
                      imcp messages chats list --limit 10
                      imcp messages chats list --query family
                      imcp messages chats list --participant +15551234567 \\
                        --participant ann@example.com

                    The conversation with the latest message comes first.
                    Each line ends with the identifier that "imcp messages list --chat-id" takes.
                    Put it in quotes, because it can have semicolons.
                    If iMCP can't read Messages yet, turn on Messages in the iMCP menu to give it access.

                    Tool: messages_chats
                    """
            )
            static let uses = [
                ToolUse("messages_chats", ["query": "query", "participant": "participants", "limit": "limit"])
            ]

            @Option(help: "Text in the conversation's name, or in a participant's phone number or email address.")
            var query: String?

            @Option(
                help: ArgumentHelp(
                    "The phone number or email address of a person in the conversation. Repeat it for more.",
                    valueName: "handle"
                )
            )
            var participant: [String] = []

            @Option(
                name: [.customShort("L"), .long],
                help: "The most conversations to show, from 1 to 200. The default is 30.",
                transform: PositiveNumber.parse
            )
            var limit: Int?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["query": query, "participant": participant, "limit": limit])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let chats = GenericText.listElements(of: result) else {
                    return GenericText.format(result, style: style)
                }
                return ColumnText.format(
                    chats.map { chat in
                        let id = chat["@id"]?.scalarText ?? ""
                        return [
                            title(of: chat) ?? "(no name)",
                            chat["lastMessageDate"]?.scalarText.map { LocalTime.text($0) } ?? "", id,
                        ]
                    },
                    style: style
                )
            }

            static let defaultLimit = 30
            static let maximumLimit: Int? = 200

            static func count(in result: JSONText) -> Int {
                GenericText.listElements(of: result)?.count ?? 0
            }

            static func notes(for result: JSONText) -> [String] {
                guard result["truncated"] == .bool(true) else { return [] }
                return ["The search covered only the conversations with the latest messages."]
            }
        }
    }

    struct Attachment: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save an attachment of a message to a file.",
            discussion: """
                Examples:
                  imcp messages attachment 1A2B3C4D-0000-0000-0000-000000000000 -o photo.heic

                "imcp messages list --attachments" lists the identifiers.
                With --json, the command prints the tool's result, which has the file in base64.
                If iMCP can't read Messages yet, turn on Messages in the iMCP menu to give it access.

                Tool: messages_attachment_read
                """
        )
        static let uses = [ToolUse("messages_attachment_read", ["id": "id", "max-bytes": "maxBytes"])]

        @Argument(help: "The attachment's identifier.")
        var id: String

        @Option(help: "Refuse a file larger than this, up to 104857600 bytes. Without it, the limit is 26214400 bytes.")
        var maxBytes: Int?

        @OptionGroup var file: FileOptions
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard !output.json || file.path == nil else {
                throw ValidationError("Give --json or --output, not both.")
            }
        }

        func call() -> ToolCall {
            Self.use.call(["id": id, "max-bytes": maxBytes])
        }

        /// Calls the tool and writes the file from its result.
        ///
        /// Other tools return a file as image or audio content, which ``FileOptions`` writes.
        /// This one can return a file of any type, and returns it as base64 in JSON.
        func run() throws {
            try reportingFailures { environment in
                if !output.json { try file.check(environment) }
                let result = try ToolSession(environment: environment).call(call())
                try result.throwIfError()
                if output.json {
                    try environment.printResult(result, asJSON: true, text: Self.text)
                } else {
                    _ = try file.write(try Self.decodingFile(in: result), environment: environment)
                }
            }
        }

        /// Returns `result` with the file that its JSON holds as its only content.
        private static func decodingFile(in result: ToolResult) throws -> ToolResult {
            guard let value = try? JSONText(parsing: result.text),
                let data = value["content"]?.scalarText.flatMap({ Data(base64Encoded: $0) })
            else {
                throw CommandFailure(code: .failure, message: "The tool returned an attachment that imcp can't read.")
            }
            let type = value["encodingFormat"]?.scalarText ?? "application/octet-stream"
            return ToolResult(content: [.file(data, mimeType: type)])
        }
    }
}
