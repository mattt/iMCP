import ArgumentParser

/// `imcp voicemail`
struct VoicemailCommand: ServiceCommand {
    static let serviceName = "Voicemail"
    static let configuration = CommandConfiguration(
        commandName: "voicemail",
        abstract: "List your voicemails, read their transcripts, and save their audio.",
        subcommands: [List.self, Transcript.self, Audio.self]
    )

    struct List: LimitedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List voicemails, newest first.",
            discussion: """
                Examples:
                  imcp voicemail list --limit 5
                  imcp voicemail list --sender 555-1234 --start 2026-12-01 --mailbox all

                Each line ends with the identifier that the other voicemail commands take.
                If iMCP can't read voicemail yet, it opens a window on the Mac to ask for access.

                Tool: voicemails_fetch
                """
        )
        static let uses = [
            ToolUse(
                "voicemails_fetch",
                [
                    "sender": "sender", "start": "start", "end": "end", "type": "type", "mailbox": "mailbox",
                    "limit": "limit",
                ]
            )
        ]

        enum Kind: String, CaseIterable, ExpressibleByArgument {
            case carrierVoicemail, faceTimeAudio, faceTimeVideo
        }

        enum Mailbox: String, CaseIterable, ExpressibleByArgument {
            case inbox, blocked, deleted, all
        }

        @Option(help: "Part of the sender's phone number or address.")
        var sender: String?

        @Option(help: ArgumentHelp("The earliest date or time, in ISO 8601.", valueName: "date"))
        var start: String?

        @Option(help: ArgumentHelp("The latest date, or the time to stop before, in ISO 8601.", valueName: "date"))
        var end: String?

        @Option(help: "Show only messages of this type.")
        var type: Kind?

        @Option(help: "The mailbox to read. The default is the inbox.")
        var mailbox: Mailbox?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most voicemails to show. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "sender": sender, "start": start, "end": end, "type": type?.rawValue, "mailbox": mailbox?.rawValue,
                "limit": limit,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let voicemails = result["itemListElement"]?.elements else {
                return GenericText.format(result, style: style)
            }
            return ColumnText.format(
                voicemails.map { voicemail in
                    let mailbox = voicemail["mailbox"]?.scalarText ?? ""
                    return [
                        voicemail["sender"]?.scalarText ?? "",
                        voicemail["date"]?.scalarText.map { LocalTime.text($0) } ?? "",
                        voicemail["duration"]?.scalarText ?? "",
                        voicemail["isRead"] == .bool(false) ? "unread" : "",
                        voicemail["transcribed"] == .bool(true) ? "transcribed" : "",
                        voicemail["hasAudio"] == .bool(false) ? "no audio" : "",
                        mailbox == "inbox" ? "" : mailbox,
                        voicemail["@id"]?.scalarText ?? "",
                    ]
                },
                style: style
            )
        }

        static let defaultLimit = 30

        static func count(in result: JSONText) -> Int {
            result["itemListElement"]?.elements?.count ?? 0
        }

        static func notes(for result: JSONText) -> [String] {
            ResultNote.empty(result["itemListElement"])
        }
    }

    struct Transcript: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the transcript of a voicemail.",
            discussion: """
                Examples:
                  imcp voicemail transcript 42

                If iMCP can't read voicemail yet, it opens a window on the Mac to ask for access.

                Tool: voicemail_transcript_fetch
                """
        )
        static let uses = [ToolUse("voicemail_transcript_fetch", ["id": "id"])]

        @Argument(help: "The voicemail's identifier, from \"imcp voicemail list\".")
        var id: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let text = result["text"]?.scalarText else { return GenericText.format(result, style: style) }
            return TextStyle.printable(text)
        }
    }

    struct Audio: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save the audio of a voicemail to a file.",
            discussion: """
                Examples:
                  imcp voicemail audio 42 -o voicemail.amr

                The audio of a carrier's voicemail is usually AMR, for a name that ends in .amr.
                Other audio is MPEG-4, for a name that ends in .m4a.

                If iMCP can't read voicemail yet, it opens a window on the Mac to ask for access.

                Tool: voicemail_audio_fetch
                """
        )
        static let uses = [ToolUse("voicemail_audio_fetch", ["id": "id"])]

        @Argument(help: "The voicemail's identifier, from \"imcp voicemail list\".")
        var id: String

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
        }

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }
    }
}
