import ArgumentParser

/// `imcp shortcuts`
struct ShortcutsCommand: ServiceCommand {
    static let serviceName = "Shortcuts"
    static let configuration = CommandConfiguration(
        commandName: "shortcuts",
        abstract: "List and run your shortcuts.",
        subcommands: [List.self, Run.self]
    )

    struct List: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List your shortcuts.",
            discussion: """
                Examples:
                  imcp shortcuts list

                Tool: shortcuts_list
                """
        )
        static let uses = [ToolUse("shortcuts_list")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        /// Prints each name whole, because the name is what "imcp shortcuts run" takes.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let names = result.elements else { return GenericText.format(result, style: style) }
            return names.map { TextStyle.printable($0.scalarText ?? "") }.joined(separator: "\n")
        }
    }

    struct Run: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Run a shortcut, after you approve it on the Mac's screen.",
            discussion: """
                Examples:
                  imcp shortcuts run "Resize Images"
                  imcp shortcuts run Translate --text "Good morning"
                  imcp shortcuts run Summarize --input notes.txt

                A shortcut can change or delete things. iMCP shows a window that asks you before each run.
                The command waits for the shortcut and prints its output.

                Tool: shortcuts_run
                """
        )
        // The property is named "input", but in every command --input names a file.
        static let uses = [ToolUse("shortcuts_run", ["name": "name", "text": "input", "input": "input"])]

        @Argument(help: "The shortcut's name.")
        var name: String

        // The text can start with a dash.
        @Option(parsing: .unconditional, help: "Text to give to the shortcut.")
        var text: String?

        /// A file with text for the shortcut.
        @OptionGroup var input: InputOptions
        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard text == nil || input.path == nil else {
                throw ValidationError("Give the text with --text or --input, not both.")
            }
        }

        func call() throws -> ToolCall {
            Self.use.call(["name": name, "text": try text ?? input.text()])
        }

        /// Prints only the shortcut's output, so that another program can read it.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard result["success"] == .bool(true) else { return GenericText.format(result, style: style) }
            return TextStyle.printable(result["output"]?.scalarText ?? "")
        }
    }
}
