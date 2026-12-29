import ArgumentParser

/// `imcp voice-memos`
struct VoiceMemosCommand: ServiceCommand {
    static let serviceName = "Voice Memos"
    static let configuration = CommandConfiguration(
        commandName: "voice-memos",
        abstract: "List your voice memos, read their transcripts, and save their audio.",
        subcommands: [List.self, Transcript.self, Audio.self]
    )

    struct List: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List recordings, newest first.",
            discussion: """
                Examples:
                  imcp voice-memos list --query interview
                  imcp voice-memos list --folder Work --start 2026-12-01 --limit 10

                Each line ends with the identifier that the other voice-memos commands take.
                If iMCP can't read Voice Memos yet, it opens a window on the Mac to ask for access.

                Tool: voice_memos_fetch
                """
        )
        static let uses = [
            ToolUse(
                "voice_memos_fetch",
                [
                    "query": "query", "folder": "folder", "start": "start", "end": "end",
                    "recently-deleted": "recentlyDeleted", "limit": "limit", "cursor": "cursor",
                ]
            )
        ]

        @Option(help: "Text in the recording's title.")
        var query: String?

        @Option(help: "The name of a folder in Voice Memos.")
        var folder: String?

        @Option(help: ArgumentHelp("The earliest date or time, in ISO 8601.", valueName: "date"))
        var start: String?

        @Option(help: ArgumentHelp("The latest date, or the time to stop before, in ISO 8601.", valueName: "date"))
        var end: String?

        @Flag(help: "Show the recordings in Recently Deleted instead.")
        var recentlyDeleted = false

        @Option(
            name: [.customShort("L"), .long],
            help: "The most recordings to show. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "Where to continue, as the last list with the same flags said.")
        var cursor: String?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "query": query, "folder": folder, "start": start, "end": end,
                "recently-deleted": recentlyDeleted ? true : nil, "limit": limit, "cursor": cursor,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let recordings = result["itemListElement"]?.elements else {
                return GenericText.format(result, style: style)
            }
            return ColumnText.format(
                recordings.map { recording in
                    [
                        recording["title"]?.scalarText ?? "(no title)",
                        recording["folder"]?.scalarText ?? "",
                        recording["date"]?.scalarText.map { LocalTime.text($0) } ?? "",
                        recording["duration"]?.scalarText ?? "",
                        recording["transcribed"] == .bool(true) ? "transcribed" : "",
                        recording["hasAudio"] == .bool(false) ? "no audio" : "",
                        recording["@id"]?.scalarText ?? "",
                    ]
                },
                cutting: 2,
                style: style
            )
        }

        static func notes(for result: JSONText) -> [String] {
            ResultNote.empty(result["itemListElement"])
                + ResultNote.nextPage(flag: "--cursor", value: result["nextCursor"])
        }
    }

    struct Transcript: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the transcript that Voice Memos made of a recording.",
            discussion: """
                Examples:
                  imcp voice-memos transcript 42
                  imcp voice-memos transcript 42 --timestamps

                If iMCP can't read Voice Memos yet, it opens a window on the Mac to ask for access.

                Tool: voice_memo_transcript_fetch
                """
        )
        static let uses = [ToolUse("voice_memo_transcript_fetch", ["id": "id", "timestamps": "timestamps"])]

        @Argument(help: "The recording's identifier, from \"imcp voice-memos list\".")
        var id: String

        @Flag(help: "Show each word on its own line, with its start and end in seconds.")
        var timestamps = false

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id, "timestamps": timestamps ? true : nil])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            // The tool returns segments only when it's asked for timestamps.
            if let segments = result["segment"]?.elements, !segments.isEmpty {
                return segments.map { segment in
                    let times = ["start", "end"].compactMap { segment[$0]?.scalarText }.joined(separator: "-")
                    return [times, TextStyle.singleLine(segment["text"]?.scalarText ?? "")]
                        .filter { !$0.isEmpty }.joined(separator: "  ")
                }.joined(separator: "\n")
            }
            guard let text = result["text"]?.scalarText else { return GenericText.format(result, style: style) }
            return TextStyle.printable(text)
        }
    }

    struct Audio: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save the audio of a recording to a file.",
            discussion: """
                Examples:
                  imcp voice-memos audio 42 -o interview.m4a

                The audio is usually MPEG-4, for a name that ends in .m4a.
                A recording that Voice Memos keeps as a QuickTime file is for a name that ends in .qta.

                If iMCP can't read Voice Memos yet, it opens a window on the Mac to ask for access.

                Tool: voice_memo_audio_fetch
                """
        )
        static let uses = [ToolUse("voice_memo_audio_fetch", ["id": "id", "max-bytes": "maxBytes"])]

        @Argument(help: "The recording's identifier, from \"imcp voice-memos list\".")
        var id: String

        @Option(help: "Refuse a file larger than this, up to 104857600 bytes. Without it, the limit is 26214400 bytes.")
        var maxBytes: Int?

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
        }

        func call() -> ToolCall {
            Self.use.call(["id": id, "max-bytes": maxBytes])
        }
    }
}
