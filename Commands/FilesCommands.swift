import ArgumentParser
import Foundation
import MCP

/// `imcp files`
struct FilesCommand: ServiceCommand {
    static let serviceName = "Files"
    static let configuration = CommandConfiguration(
        commandName: "files",
        abstract: "Read, search, and change the folders that you share with iMCP.",
        discussion: """
            A path is a shared folder's name and then the path inside it, such as Documents/Taxes/2025.pdf.
            It isn't relative to the current directory. "imcp files roots" lists the shared folders.
            """,
        subcommands: [
            Roots.self, List.self, View.self, Read.self, Search.self, Tags.self,
            Write.self, Append.self, MakeDirectory.self, Move.self, Trash.self,
        ]
    )

    static let pathHelp: ArgumentHelp = "The shared folder's name, then the path inside it."

    // MARK: - Reading

    struct Roots: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the shared folders, and whether iMCP can change files in them.",
            discussion: """
                Examples:
                  imcp files roots

                Tool: files_roots
                """
        )
        static let uses = [ToolUse("files_roots")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }
    }

    struct List: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the files and folders in a folder.",
            discussion: """
                Examples:
                  imcp files list Documents
                  imcp files list Documents/Notes --glob "*.md" --limit 20

                Tool: files_list
                """
        )
        static let uses = [
            ToolUse(
                "files_list",
                [
                    "path": "path", "glob": "glob", "include-hidden": "includeHidden",
                    "limit": "limit", "offset": "offset",
                ]
            )
        ]

        @Argument(help: pathHelp)
        var path: String

        @Option(help: "List only names that match this pattern, such as \"*.md\".")
        var glob: String?

        @Flag(help: "Include files whose names start with a dot.")
        var includeHidden = false

        @Option(
            name: [.customShort("L"), .long],
            help: "The most entries to list, up to 500. The default is 100.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "The number of entries to skip.")
        var offset: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "path": path, "glob": glob, "include-hidden": includeHidden ? true : nil,
                "limit": limit, "offset": offset,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let entries = result["entries"]?.elements else {
                return GenericText.format(result, style: style)
            }
            // Every entry is in the folder that the person named, so its path says nothing new.
            return IdentifiedText.list(entries, key: "name", nameKeys: [], omitting: ["path"], style: style)
        }

        static func notes(for result: JSONText) -> [String] {
            ResultNote.empty(result["entries"]) + ResultNote.nextPage(flag: "--offset", value: result["nextOffset"])
        }
    }

    struct View: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the type, size, dates, and Finder tags of a file or folder.",
            discussion: """
                Examples:
                  imcp files view Documents/Taxes/2025.pdf
                  imcp files view Documents/notes.txt --include-hash

                Tool: files_stat
                """
        )
        static let uses = [ToolUse("files_stat", ["path": "path", "include-hash": "includeHash"])]

        @Argument(help: pathHelp)
        var path: String

        @Flag(help: "Include the SHA-256 of the file's content.")
        var includeHash = false

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["path": path, "include-hash": includeHash ? true : nil])
        }
    }

    struct Read: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print a file, or a part of it.",
            discussion: """
                Examples:
                  imcp files read Documents/notes.txt
                  imcp files read Documents/photo.png -o photo.png
                  imcp files read Documents/log.txt --offset 262144 --max-bytes 1000

                This reads the whole file, or from --offset to its end, unless you give --max-bytes.
                With --max-bytes or --json, one call reads one part, and more can follow it.
                Text is printed in UTF-8. With --output to a file, the file is an exact copy,
                unless you give --format text.

                Tool: files_read
                """
        )
        static let uses = [
            ToolUse(
                "files_read",
                ["path": "path", "format": "format", "max-bytes": "maxBytes", "offset": "offset"]
            )
        ]

        enum Format: String, CaseIterable, ExpressibleByArgument {
            case auto, text, base64
        }

        @Argument(help: pathHelp)
        var path: String

        @Option(help: "How iMCP reads the file. With base64, any file is read as bytes, which are printed decoded.")
        var format: Format?

        @Option(help: "Read one part, of at most this many bytes. The most is 1048576, and 262144 for bytes.")
        var maxBytes: Int?

        @Option(help: "The byte to start at.")
        var offset: Int?

        @OptionGroup var file: FileOptions
        @OptionGroup var output: OutputOptions

        func validate() throws {
            if output.json, file.path != nil {
                throw ValidationError("Give --json or --output, not both.")
            }
        }

        /// The tool can take a binary file without a zero byte near its start for text in an old encoding.
        /// It recognizes a PDF, but not every other type.
        /// A copy of the text that it decodes would be damaged, so a copy asks for the bytes.
        func call() -> ToolCall {
            let isCopy = file.path != nil && file.path != "-"
            let format = format ?? (isCopy ? .base64 : nil)
            return Self.use.call(["path": path, "format": format?.rawValue, "max-bytes": maxBytes, "offset": offset])
        }

        /// Prints the file's content itself, unless the person asks for the tool's JSON.
        func run() throws {
            let call = call()
            try reportingFailures { environment in
                let session = try ToolSession(environment: environment)
                let showsText = environment.isOutputTerminal && (file.path == nil || file.path == "-")
                var part = try session.call(call)
                if part.isError, call.arguments["format"] == nil, !output.json, !showsText {
                    // The tool refuses a large binary file unless the call asks for its bytes.
                    // For any other problem this call fails too, and the first one has the better message.
                    var bytes = call
                    bytes.arguments["format"] = "base64"
                    let retry = try session.call(bytes)
                    if !retry.isError { part = retry }
                }
                try part.throwIfError()
                guard !output.json, var value = try? JSONText(parsing: part.text),
                    var content = Self.content(of: value)
                else {
                    return try environment.printResult(part, asJSON: output.json, text: Self.text)
                }
                if maxBytes == nil {
                    let first = value
                    var position = offset ?? 0
                    while let next = value["nextOffset"]?.scalarText.flatMap(Int.init), next > position {
                        position = next
                        var following = call
                        following.arguments["offset"] = .int(next)
                        following.arguments["format"] = content.isText ? "text" : "base64"
                        part = try session.call(following)
                        try part.throwIfError()
                        value = try JSONText(parsing: part.text)
                        guard let more = Self.content(of: value), value["modified"] == first["modified"],
                            value["size"] == first["size"]
                        else {
                            throw CommandFailure(code: .failure, message: "The file changed while iMCP read it.")
                        }
                        content.data += more.data
                    }
                    if value["nextOffset"]?.scalarText == nil, value["truncated"] == .bool(true) {
                        // The tool returns UTF-16 text only from the start, so one larger part is all there is to ask for.
                        var larger = call
                        larger.arguments["maxBytes"] = 1_048_576
                        part = try session.call(larger)
                        try part.throwIfError()
                        value = try JSONText(parsing: part.text)
                        guard value["truncated"] != .bool(true), let whole = Self.content(of: value) else {
                            throw CommandFailure(
                                code: .failure,
                                message: "iMCP can't read this text whole. Use -o or --format base64 to copy the file."
                            )
                        }
                        content = whole
                    }
                }
                if content.isText, showsText {
                    let text = TextStyle.printable(String(decoding: content.data, as: UTF8.self))
                    if !text.isEmpty { try environment.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8)) }
                } else {
                    let bytes = ToolResult(content: [.file(content.data, mimeType: "application/octet-stream")])
                    _ = try file.write(bytes, environment: environment)
                }
                if let next = value["nextOffset"]?.scalarText {
                    environment.printMessage("There is more of this file. Use --offset \(next) to read it.")
                } else if value["truncated"] == .bool(true) {
                    environment.printMessage(value["note"]?.scalarText ?? "There is more of this file.")
                }
            }
        }

        /// Returns the bytes in a result of `files_read`, or `nil` if it has none that `imcp` can read.
        static func content(of result: JSONText) -> (data: Data, isText: Bool)? {
            guard let content = result["content"]?.scalarText else { return nil }
            guard result["format"]?.scalarText == "base64" else { return (Data(content.utf8), true) }
            return Data(base64Encoded: content).map { ($0, false) }
        }
    }

    struct Search: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find files by name, by the text in them, or both.",
            discussion: """
                Examples:
                  imcp files search --name invoice
                  imcp files search Documents/Notes --name "*.md" --content "budget"

                Without a path, the search covers every shared folder.
                It looks for text only in files up to 2 MB.

                Tool: files_search
                """
        )
        static let uses = [
            ToolUse(
                "files_search",
                [
                    "path": "path", "name": "name", "content": "content", "include-hidden": "includeHidden",
                    "limit": "limit", "time-budget-seconds": "timeBudgetSeconds",
                ]
            )
        ]

        @Argument(help: "The folder to search: a shared folder's name, then the path inside it.")
        var path: String?

        @Option(help: "A pattern such as \"*.swift\", or part of a file's name.")
        var name: String?

        @Option(help: "Text to find in files.")
        var content: String?

        @Flag(help: "Include files and folders whose names start with a dot.")
        var includeHidden = false

        @Option(
            name: [.customShort("L"), .long],
            help: "The most matches to show, up to 200. The default is 50.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "How long to search, in seconds, up to 30. The default is 10.")
        var timeBudgetSeconds: Double?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard name?.isEmpty == false || content?.isEmpty == false else {
                throw ValidationError("Give --name, --content, or both.")
            }
        }

        func call() -> ToolCall {
            Self.use.call([
                "path": path, "name": name, "content": content, "include-hidden": includeHidden ? true : nil,
                "limit": limit, "time-budget-seconds": timeBudgetSeconds,
            ])
        }

        /// One line for each match, as `grep` prints them: the path, and the line's number and text.
        /// On a terminal, only the text is cut, so that a person can copy the path.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let matches = result["matches"]?.elements else {
                return GenericText.format(result, style: style)
            }
            return matches.map { match -> String in
                var line = IdentifiedText.printableLine(match["path"]?.scalarText ?? "")
                if match["type"]?.scalarText == "directory" { line += "/" }
                guard let number = match["line"]?.scalarText else { return line }
                line += ":\(number): "
                let text = TextStyle.singleLine(match["text"]?.scalarText ?? "")
                return line + (style.width.map { TextStyle.truncated(text, to: max($0 - line.count, 20)) } ?? text)
            }.joined(separator: "\n")
        }

        static func notes(for result: JSONText) -> [String] {
            var notes: [String] = []
            if result["matches"]?.elements?.isEmpty == true { notes.append("No results.") }
            if result["truncated"] == .bool(true) {
                notes.append("There are more matches. Use a higher --limit, up to 200, or search a smaller folder.")
            }
            if result["timedOut"] == .bool(true) {
                notes.append(
                    "The search ran out of time. Search a smaller folder, or use --time-budget-seconds, up to 30."
                )
            }
            if let skipped = result["skippedLargeFiles"]?.scalarText, skipped != "0" {
                notes.append("The search skipped the text of files that are larger than 2 MB: \(skipped).")
            }
            return notes
        }
    }

    // MARK: - Tags

    struct Tags: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show and change Finder tags.",
            subcommands: [List.self, Edit.self]
        )

        /// Returns why each path in a result failed.
        static func problems(in result: JSONText) -> [String] {
            var problems = (result["failed"]?.elements ?? []).map {
                "\($0["path"]?.scalarText ?? ""): \($0["error"]?.scalarText ?? "The tool failed.")"
            }
            // An item that was tagged in part says why. One path has a result that is the item itself.
            for item in result["items"]?.elements ?? [result] where item["partial"] == .bool(true) {
                problems.append("\(item["path"]?.scalarText ?? ""): \(item["error"]?.scalarText ?? "")")
            }
            if let stopped = result["stopped"]?.scalarText { problems.append(stopped) }
            return problems
        }

        static func failure(in result: JSONText) -> CommandFailure? {
            guard !problems(in: result).isEmpty else { return nil }
            return CommandFailure(code: .failure, message: "The tool failed for some of the paths.")
        }

        /// Returns one line for each of several paths. The paths that failed go to standard error.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let items = result["items"]?.elements else { return GenericText.format(result, style: style) }
            return IdentifiedText.list(items, key: "path", nameKeys: [], style: style)
        }

        struct List: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the Finder tags of files and folders.",
                discussion: """
                    Examples:
                      imcp files tags list Documents/Taxes/2025.pdf
                      imcp files tags list Documents/a.txt Documents/b.txt

                    Tool: files_tags
                    """
            )
            /// One path has a tool error of its own. Several paths have a list of those that failed.
            static let one = ToolUse("files_tags", ["path": "path"])
            static let several = ToolUse("files_tags", ["path": "paths"])
            static let uses = [one, several]

            @Argument(help: pathHelp)
            var path: [String]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                path.count == 1 ? Self.one.call(["path": path[0]]) : Self.several.call(["path": path])
            }

            static func text(for result: JSONText, style: TextStyle) -> String { Tags.text(for: result, style: style) }
            static func notes(for result: JSONText) -> [String] { problems(in: result) }
            static func failure(in result: JSONText) -> CommandFailure? { Tags.failure(in: result) }
        }

        struct Edit: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Change the Finder tags of files and folders.",
                discussion: """
                    Examples:
                      imcp files tags edit Documents/plan.txt --tag Work --tag Urgent:red
                      imcp files tags edit Documents/a.txt Documents/b.txt --tag Work --mode remove

                    This changes files, without asking first. With --mode replace, the tags that a file has now are lost,
                    and without --tag, that removes them all.
                    A tag without a color takes the color that it has in Finder.
                    If a tag's own name ends in a colon and a color, add another color, such as --tag Status:red:none.

                    Tool: files_set_tags
                    """
            )
            static let one = ToolUse("files_set_tags", ["path": "path", "tag": "tags", "mode": "mode"])
            static let several = ToolUse("files_set_tags", ["path": "paths", "tag": "tags", "mode": "mode"])
            static let uses = [one, several]

            enum Mode: String, CaseIterable, ExpressibleByArgument {
                case add, replace, remove
            }

            /// The colors that Finder has for tags.
            static let colors = ["none", "gray", "green", "purple", "blue", "yellow", "red", "orange"]

            @Argument(help: pathHelp)
            var path: [String]

            @Option(
                help: ArgumentHelp(
                    "A tag, and its color if you want to set it: \(colors.joined(separator: ", ")). Repeat the flag for more.",
                    valueName: "name[:color]"
                )
            )
            var tag: [String] = []

            @Option(help: "Add the tags to those of the file, replace them, or remove the tags. The default is add.")
            var mode: Mode?

            @OptionGroup var output: OutputOptions

            func validate() throws {
                // Replacing a file's tags with none is how to clear them.
                guard !tag.isEmpty || mode == .replace else { throw ValidationError("Give at least one --tag.") }
            }

            func call() -> ToolCall {
                let use = path.count == 1 ? Self.one : Self.several
                let paths: any ToolInput = path.count == 1 ? path[0] : path
                return use.call([
                    "path": paths, "tag": Value.array(tag.map(Self.value)), "mode": mode?.rawValue,
                ])
            }

            static func text(for result: JSONText, style: TextStyle) -> String { Tags.text(for: result, style: style) }
            static func notes(for result: JSONText) -> [String] { problems(in: result) }
            static func failure(in result: JSONText) -> CommandFailure? { Tags.failure(in: result) }

            /// Returns the tag that `text` names. A colon can be part of a name if no color follows it.
            static func value(from text: String) -> Value {
                guard let colon = text.lastIndex(of: ":"), colon != text.startIndex else {
                    return ["name": .string(text)]
                }
                let color = text[text.index(after: colon)...].lowercased()
                guard colors.contains(color) else { return ["name": .string(text)] }
                return ["name": .string(String(text[..<colon])), "color": .string(color)]
            }
        }
    }

    // MARK: - Changing

    /// Returns the text to write: the file that `--input` names, or standard input.
    private static func content(from input: InputOptions, for command: some ParsableCommand) throws -> String {
        var content = ""
        // `call()` runs before the command reports its failures, so this reports a file that can't be read.
        try command.reportingFailures { environment in
            guard input.path != nil || !environment.isInputTerminal else {
                throw ValidationError("Give the text with --input <file>, or send it to standard input.")
            }
            // `InputOptions.text()` drops a byte order mark, which is a part of the file.
            guard let text = String(validating: try environment.readFile(input.path ?? "-"), as: UTF8.self) else {
                throw ValidationError("\(input.path ?? "Standard input") isn't UTF-8 text.")
            }
            content = text
        }
        return content
    }

    struct Write: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a text file, from standard input or a file.",
            discussion: """
                Examples:
                  imcp files write Documents/list.txt --input list.txt --overwrite
                  echo "Buy milk" | imcp files write Documents/list.txt

                This changes files, without asking first. iMCP refuses to replace a file that exists
                unless you give --overwrite, --expected-modified, or --expected-sha256.
                A file that is replaced doesn't go to the Trash.

                Tool: files_write
                """
        )
        static let uses = [
            ToolUse(
                "files_write",
                [
                    "path": "path", "input": "content", "overwrite": "overwrite",
                    "expected-modified": "expectedModified", "expected-sha256": "expectedSha256",
                ]
            )
        ]

        @Argument(help: pathHelp)
        var path: String

        @OptionGroup var input: InputOptions

        @Flag(help: "Replace the file if it exists, whatever is in it now.")
        var overwrite = false

        @Option(help: "Replace the file only if it still has this modified date, from \"imcp files view\".")
        var expectedModified: String?

        @Option(
            name: .customLong("expected-sha256"),
            help: "Replace the file only if it still has this SHA-256, from \"imcp files view --include-hash\"."
        )
        var expectedSHA256: String?

        @OptionGroup var output: OutputOptions

        func call() throws -> ToolCall {
            Self.use.call([
                "path": path, "input": try content(from: input, for: self), "overwrite": overwrite ? true : nil,
                "expected-modified": expectedModified, "expected-sha256": expectedSHA256,
            ])
        }
    }

    struct Append: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add text to the end of a file, from standard input or a file.",
            discussion: """
                Examples:
                  imcp files append Documents/log.txt --input today.txt --create-if-missing
                  echo "Buy milk" | imcp files append Documents/list.txt

                This changes a file, without asking first.
                iMCP adds the text in the file's own encoding: UTF-8, UTF-16, or Windows text.
                If that encoding isn't clear, or doesn't have a character of the text,
                the command fails and the file stays as it is.

                Tool: files_append
                """
        )
        static let uses = [
            ToolUse(
                "files_append",
                ["path": "path", "input": "content", "create-if-missing": "createIfMissing"]
            )
        ]

        @Argument(help: pathHelp)
        var path: String

        @OptionGroup var input: InputOptions

        @Flag(help: "Create the file if it doesn't exist.")
        var createIfMissing = false

        @OptionGroup var output: OutputOptions

        func call() throws -> ToolCall {
            Self.use.call([
                "path": path, "input": try content(from: input, for: self),
                "create-if-missing": createIfMissing ? true : nil,
            ])
        }
    }

    struct MakeDirectory: ToolCommand {
        static let configuration = CommandConfiguration(
            commandName: "mkdir",
            abstract: "Create a folder, and the folders above it that don't exist.",
            discussion: """
                Examples:
                  imcp files mkdir Documents/Taxes/2026

                This makes a change, without asking first.

                Tool: files_mkdir
                """
        )
        static let uses = [ToolUse("files_mkdir", ["path": "path"])]

        @Argument(help: pathHelp)
        var path: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["path": path])
        }
    }

    struct Move: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move or rename a file or folder.",
            discussion: """
                Examples:
                  imcp files move Documents/draft.txt Documents/final.txt
                  imcp files move Downloads/report.pdf Documents/Reports/report.pdf

                This changes files, without asking first. The destination is the whole new path,
                which must not exist, in a folder that does.

                Tool: files_move
                """
        )
        static let uses = [ToolUse("files_move", ["path": "from", "destination": "to"])]

        @Argument(help: pathHelp)
        var path: String

        @Argument(help: "The new path, written the same way.")
        var destination: String

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["path": path, "destination": destination])
        }
    }

    struct Trash: ConfirmedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move files and folders to the Trash.",
            discussion: """
                Examples:
                  imcp files trash Documents/draft.txt
                  imcp files trash Documents/a.txt Documents/b.txt --yes

                This removes files, and asks first. You can put them back from the Trash.
                The command moves each path in turn and goes on after one that fails.
                With several paths, --json prints one result for each path that it moved.

                Tool: files_trash
                """
        )
        static let uses = [ToolUse("files_trash", ["path": "path"])]

        @Argument(help: pathHelp)
        var path: [String]

        @OptionGroup var confirmation: ConfirmationOptions
        @OptionGroup var output: OutputOptions

        var question: String {
            path.count == 1
                ? "Move \"\(path[0])\" to the Trash?"
                : "Move \(path.count) items to the Trash: \(path.map { "\"\($0)\"" }.joined(separator: ", "))?"
        }

        /// The calls for every path. The tool takes one path at a time.
        var calls: [ToolCall] { path.map { Self.use.call(["path": $0]) } }

        func call() -> ToolCall { calls[0] }

        func run() throws {
            try reportingFailures { environment in
                try confirm(environment)
                let session = try ToolSession(environment: environment)
                var failures = 0
                for call in calls {
                    let result = try session.call(call)
                    do {
                        try result.throwIfError()
                    } catch let failure as CommandFailure {
                        environment.printMessage("imcp: \(failure.message)")
                        failures += 1
                        continue
                    }
                    try environment.printResult(result, asJSON: output.json, text: Self.text)
                }
                if failures > 0 { throw ExitCode(CommandExitCode.failure.rawValue) }
            }
        }
    }
}
