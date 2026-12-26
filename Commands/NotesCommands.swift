import ArgumentParser
import Foundation
import MCP

/// `imcp notes`
struct NotesCommand: ServiceCommand {
    static let serviceName = "Notes"
    static let configuration = CommandConfiguration(
        commandName: "notes",
        abstract: "List, read, and create notes.",
        subcommands: [
            List.self,
            View.self,
            Create.self,
            Attachments.self,
            Folders.self,
            SmartFolders.self,
            Tags.self,
            Accounts.self,
            Stats.self,
        ]
    )

    enum Feature: String, CaseIterable, ExpressibleByArgument, ToolInput {
        case attachment, checklist, table, link, drawing, image, pdf, audio, video, scan
        var toolValue: Value? { .string(rawValue) }
    }

    /// How `view` prints a note.
    enum ReadFormat: String, CaseIterable, ExpressibleByArgument, ToolInput {
        case markdown, plain
        var toolValue: Value? { .string(rawValue) }
    }

    /// How the body that `create` takes is written.
    enum BodyFormat: String, CaseIterable, ExpressibleByArgument, ToolInput {
        case plaintext, markdown
        var toolValue: Value? { .string(rawValue) }
    }
}

// MARK: - Notes

extension NotesCommand {
    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and search notes, starting with the last one edited.",
            discussion: """
                Examples:
                  imcp notes list --limit 10
                  imcp notes list --query recipe --folder Kitchen
                  imcp notes list --tag work --tag urgent --has checklist --start 2026-12-01

                With several flags, a note has to match all of them.
                Dates are ISO 8601, in local time when they have no time zone.

                Tool: notes_fetch
                """
        )
        static let uses = [
            ToolUse(
                "notes_fetch",
                [
                    "query": "query",
                    "folder": "folder",
                    "start": "start",
                    "end": "end",
                    "tag": "tag",
                    "has": "has",
                    "pinned": "pinned",
                    "locked": "locked",
                    "min-words": "minWords",
                    "max-words": "maxWords",
                    "created-start": "createdStart",
                    "created-end": "createdEnd",
                    "include-recently-deleted": "includeRecentlyDeleted",
                    "limit": "limit",
                    "cursor": "cursor",
                ]
            )
        ]

        @Option(
            parsing: .unconditional,
            help: ArgumentHelp("Only notes with this text in the title or contents.", valueName: "text")
        )
        var query: String?

        @Option(
            help: ArgumentHelp("Only notes in the folder with this name or identifier.", valueName: "folder")
        )
        var folder: String?

        @Option(help: ArgumentHelp("Only notes last edited on or after this date.", valueName: "date"))
        var start: String?

        @Option(
            help: ArgumentHelp(
                "Only notes last edited before this date and time. A date without a time includes that day.",
                valueName: "date"
            )
        )
        var end: String?

        @Option(help: ArgumentHelp("Only notes with this tag. Repeat the flag for more.", valueName: "tag"))
        var tag: [String] = []

        @Option(help: "Only notes that contain this. Repeat the flag for more.")
        var has: [Feature] = []

        @Flag(inversion: .prefixedNo, help: "Only pinned notes, or only notes that aren't pinned.")
        var pinned: Bool?

        @Flag(inversion: .prefixedNo, help: "Only locked notes, or only notes that aren't locked.")
        var locked: Bool?

        @Option(help: ArgumentHelp("Only notes with at least this many words.", valueName: "count"))
        var minWords: Int?

        @Option(help: ArgumentHelp("Only notes with at most this many words.", valueName: "count"))
        var maxWords: Int?

        @Option(help: ArgumentHelp("Only notes created on or after this date.", valueName: "date"))
        var createdStart: String?

        @Option(
            help: ArgumentHelp(
                "Only notes created before this date and time. A date without a time includes that day.",
                valueName: "date"
            )
        )
        var createdEnd: String?

        @Flag(help: "Include notes in Recently Deleted.")
        var includeRecentlyDeleted = false

        @Option(name: [.customShort("L"), .long], help: "The most notes to print, up to 100. The default is 30.")
        var limit: Int?

        @Option(help: "Continue after an earlier list, with the cursor that it printed and the same flags.")
        var cursor: String?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            try OrganizerInput.validatePage(limit: limit)
        }

        func call() -> ToolCall {
            Self.use.call([
                "query": query,
                "folder": folder,
                "start": start,
                "end": end,
                "tag": tag,
                "has": has,
                "pinned": pinned,
                "locked": locked,
                "min-words": minWords,
                "max-words": maxWords,
                "created-start": createdStart,
                "created-end": createdEnd,
                "include-recently-deleted": includeRecentlyDeleted ? true : nil,
                "limit": limit,
                "cursor": cursor,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            let text = NoteText.list(result, style: style) { note in
                OrganizerText.Row(
                    name: note["name"]?.scalarText ?? "",
                    when: note["dateModified"]?.scalarText.map { OrganizerText.date($0) },
                    details: [
                        note["isPartOf"]?["name"]?.scalarText,
                        note["isPinned"] == .bool(true) ? "pinned" : nil,
                        note["isLocked"] == .bool(true) ? "locked" : nil,
                    ],
                    id: note["@id"]?.scalarText
                )
            }
            // What the search left out, which a person can't tell from the list.
            if let description = result["description"]?.scalarText { OrganizerText.note(description) }
            if let ids = result["unreadableNoteIDs"]?.elements?.compactMap(\.scalarText), !ids.isEmpty {
                OrganizerText.note("unreadableNoteIDs: \(ids.joined(separator: ", "))")
            }
            if let cursor = result["nextCursor"]?.scalarText {
                OrganizerText.note("More notes can match. Use --cursor \(cursor) to see the next ones.")
            }
            return text
        }
    }

    struct View: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show a note.",
            discussion: """
                Examples:
                  imcp notes view <id>
                  imcp notes view <id> --format plain
                  imcp notes view <id> --json | jq -r .text

                Tool: notes_read
                """
        )
        static let uses = [ToolUse("notes_read", ["id": "id", "format": "format"])]

        @Argument(help: "The note's identifier, from \"imcp notes list\".")
        var id: String

        @Option(help: "How to print the note's text. The default is markdown.")
        var format: ReadFormat?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id, "format": format])
        }

        /// Returns `key: value` lines, a line with `--`, and the note's text.
        static func text(for result: JSONText, style: TextStyle) -> String {
            let heading = OrganizerText.object(
                result,
                first: [
                    ("title", result["name"]?.scalarText),
                    ("folder", result["isPartOf"]?["name"]?.scalarText),
                    ("account", result["isPartOf"]?["account"]?.scalarText),
                    ("created", result["dateCreated"]?.scalarText.map { OrganizerText.date($0) }),
                    ("modified", result["dateModified"]?.scalarText.map { OrganizerText.date($0) }),
                    ("id", result["@id"]?.scalarText),
                ],
                // The abstract is the start of the text.
                shown: [
                    "name", "isPartOf", "dateCreated", "dateModified", "@id", "abstract", "encodingFormat", "text",
                ],
                style: style
            )
            guard let text = result["text"]?.scalarText, !text.isEmpty else { return heading }
            return "\(heading)\n--\n\(TextStyle.printable(text))"
        }
    }

    struct Create: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a note.",
            discussion: """
                Examples:
                  imcp notes create --title Groceries --body "Milk and eggs"
                  imcp notes create --title Plan --input plan.md --format markdown --folder Work/Projects

                This command adds a note through the Notes app, which opens if it isn't open.
                The first time, macOS asks at the Mac whether iMCP can control Notes.
                It needs "Allow tools that make changes" for Notes in iMCP's settings.
                For text that starts with three or more hyphens, use --body="---" or --input.

                Tool: notes_create
                """
        )
        static let uses = [
            ToolUse(
                "notes_create",
                [
                    "title": "title",
                    "body": "body",
                    "input": "body",
                    "format": "format",
                    "folder": "folder",
                    "account": "account",
                    "create-missing-folders": "createMissingFolders",
                ]
            )
        ]

        @Option(parsing: .unconditional, help: "The note's title, which is its first line.")
        var title: String

        @Option(parsing: .unconditional, help: "The note's text after the title.")
        var body: String?

        @OptionGroup var input: InputOptions

        @Option(help: "How the body is written. The default is plaintext.")
        var format: BodyFormat?

        @Option(
            help: ArgumentHelp(
                "The note's folder, such as Work, or Work/Projects for a folder inside another.",
                valueName: "path"
            )
        )
        var folder: String?

        @Option(help: "The account that has the folder, such as iCloud.")
        var account: String?

        @Flag(help: "Create the folders in --folder that don't exist.")
        var createMissingFolders = false

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard body == nil || input.path == nil else {
                throw ValidationError("Give the text with --body or --input, not both.")
            }
        }

        func call() throws -> ToolCall {
            Self.use.call([
                "title": title,
                "body": body,
                "input": try input.text(),
                "format": format,
                "folder": folder,
                "account": account,
                "create-missing-folders": createMissingFolders ? true : nil,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            NoteText.created(result, style: style)
        }
    }

    struct Attachments: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List a note's attachments.",
            discussion: """
                Examples:
                  imcp notes attachments <id>

                Use --json for the text that Notes recognized in images and drawings.

                Tool: notes_attachments
                """
        )
        static let uses = [ToolUse("notes_attachments", ["id": "id"])]

        @Argument(help: "The note's identifier, from \"imcp notes list\".")
        var id: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            NoteText.list(result, style: style) { attachment in
                let kind = attachment["kind"]?.scalarText
                let name = attachment["name"]?.scalarText
                return OrganizerText.Row(
                    name: name ?? kind ?? "",
                    details: [
                        name == nil ? nil : kind,
                        attachment["encodingFormat"]?.scalarText,
                        attachment["contentSize"]?.scalarText.map { "\($0) bytes" },
                        attachment["url"]?.scalarText,
                    ],
                    id: attachment["@id"]?.scalarText
                )
            }
        }
    }
}

// MARK: - Folders, tags, and accounts

extension NotesCommand {
    /// `imcp notes folders`
    struct Folders: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List and create folders.",
            subcommands: [List.self, Create.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List folders.",
                discussion: """
                    Examples:
                      imcp notes folders list

                    Tool: notes_folders
                    """
            )
            static let uses = [ToolUse("notes_folders")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                NoteText.list(result, style: style) { folder in
                    OrganizerText.Row(
                        // The path tells folders inside others apart.
                        name: (folder["path"] ?? folder["name"])?.scalarText ?? "",
                        details: [NoteText.count(folder["numberOfItems"], "note"), folder["account"]?.scalarText],
                        id: folder["@id"]?.scalarText
                    )
                }
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create a folder.",
                discussion: """
                    Examples:
                      imcp notes folders create --name Recipes
                      imcp notes folders create --name Projects --parent Work --account iCloud

                    This command adds a folder through the Notes app, which opens if it isn't open.
                    The first time, macOS asks at the Mac whether iMCP can control Notes.
                    It needs "Allow tools that make changes" for Notes in iMCP's settings.

                    Tool: notes_create_folder
                    """
            )
            static let uses = [
                ToolUse("notes_create_folder", ["name": "name", "parent": "parent", "account": "account"])
            ]

            @Option(parsing: .unconditional, help: "The folder's name.")
            var name: String

            @Option(
                help: ArgumentHelp(
                    "The folder to create it in, such as Work, or Work/Projects for a folder inside another.",
                    valueName: "path"
                )
            )
            var parent: String?

            @Option(help: "The account to create it in, such as iCloud.")
            var account: String?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["name": name, "parent": parent, "account": account])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                NoteText.created(result, style: style)
            }
        }
    }

    /// `imcp notes smart-folders`
    struct SmartFolders: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List smart folders.",
            subcommands: [List.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List smart folders and the queries that choose their notes.",
                discussion: """
                    Examples:
                      imcp notes smart-folders list
                      imcp notes smart-folders list --json | jq '.itemListElement[].rules'

                    Tool: notes_smart_folders
                    """
            )
            static let uses = [ToolUse("notes_smart_folders")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                NoteText.list(result, style: style) { folder in
                    OrganizerText.Row(
                        name: folder["name"]?.scalarText ?? "",
                        details: [folder["account"]?.scalarText, folder["query"]?.scalarText],
                        id: folder["@id"]?.scalarText
                    )
                }
            }
        }
    }

    /// `imcp notes tags`
    struct Tags: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List tags.",
            subcommands: [List.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List tags, starting with the one that most notes have.",
                discussion: """
                    Examples:
                      imcp notes tags list

                    Tool: notes_tags
                    """
            )
            static let uses = [
                ToolUse("notes_tags", ["include-recently-deleted": "includeRecentlyDeleted"])
            ]

            @Flag(help: "Count notes in Recently Deleted.")
            var includeRecentlyDeleted = false

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["include-recently-deleted": includeRecentlyDeleted ? true : nil])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                NoteText.list(result, style: style) { tag in
                    OrganizerText.Row(
                        name: tag["name"]?.scalarText ?? "",
                        details: [NoteText.count(tag["numberOfItems"], "note")]
                    )
                }
            }
        }
    }

    /// `imcp notes accounts`
    struct Accounts: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List accounts.",
            subcommands: [List.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List accounts, such as iCloud and On My Mac.",
                discussion: """
                    Examples:
                      imcp notes accounts list

                    Tool: notes_accounts
                    """
            )
            static let uses = [ToolUse("notes_accounts")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                NoteText.list(result, style: style) { account in
                    OrganizerText.Row(
                        name: account["name"]?.scalarText ?? "",
                        details: [
                            NoteText.count(account["numberOfFolders"], "folder"),
                            NoteText.count(account["numberOfItems"], "note"),
                            account["numberOfRecentlyDeletedItems"]?.scalarText.map { "\($0) recently deleted" },
                        ],
                        id: account["@id"]?.scalarText
                    )
                }
            }
        }
    }

    struct Stats: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show how many notes there are.",
            discussion: """
                Examples:
                  imcp notes stats

                Tool: notes_stats
                """
        )
        static let uses = [ToolUse("notes_stats")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }
    }
}

// MARK: - Text

/// The text format of the lists that the Notes tools return, which hold their elements in `itemListElement`.
enum NoteText {
    /// Returns one line for each element.
    static func list(_ result: JSONText, style: TextStyle, row: (JSONText) -> OrganizerText.Row) -> String {
        guard let elements = result["itemListElement"]?.elements else {
            return GenericText.format(result, style: style)
        }
        return OrganizerText.wrappedList(elements.map(row), style: style)
    }

    /// Returns a new note or folder as `key: value` lines.
    static func created(_ result: JSONText, style: TextStyle) -> String {
        OrganizerText.object(
            result,
            first: [
                ("name", result["name"]?.scalarText),
                ("folder", result["folder"]?.scalarText),
                ("account", result["account"]?.scalarText),
                ("id", result["identifier"]?.scalarText),
            ],
            // No command takes the scripting identifier.
            shown: ["name", "folder", "account", "identifier", "scriptIdentifier"],
            style: style
        )
    }

    /// Returns a count and its noun, such as `1 note`.
    static func count(_ value: JSONText?, _ noun: String) -> String? {
        value?.scalarText.map { $0 == "1" ? "1 \(noun)" : "\($0) \(noun)s" }
    }
}
