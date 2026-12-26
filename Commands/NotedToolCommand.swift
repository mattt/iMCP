import ArgumentParser

/// A command that says something on standard error after its result,
/// such as how to get the next page, or that reads its input from a file.
protocol NotedToolCommand: ToolCommand {
    /// Returns what to say after the text of `result`. The default is nothing.
    static func notes(for result: JSONText) -> [String]
}

extension NotedToolCommand {
    static func notes(for result: JSONText) -> [String] { [] }

    /// Does what ``ToolCommand`` does, with two differences:
    /// notes follow the text, and a file that `call()` can't read is reported like any other failure.
    func run() throws {
        try reportingFailures { environment in
            let call = try self.call()
            let result = try ToolSession(environment: environment).call(call)
            try result.throwIfError()
            try environment.printResult(result, asJSON: output.json, text: Self.text)
            guard !output.json, let value = try? JSONText(parsing: result.text) else { return }
            Self.notes(for: value).forEach(environment.printMessage)
        }
    }
}

/// The notes that several commands have.
enum ResultNote {
    /// Says that a list is empty.
    ///
    /// The result of a tool can hold its list in a property.
    /// `printResult` says this itself for a result that is an array or has a `@graph`.
    static func empty(_ list: JSONText?) -> [String] {
        list?.elements?.isEmpty == true ? ["No results."] : []
    }

    /// Says how to get the next page, if there is one.
    static func nextPage(flag: String, value: JSONText?) -> [String] {
        guard let value = value?.scalarText else { return [] }
        return ["There are more results. Add \(flag) \(value) to see them."]
    }
}

extension FileToolCommand {
    /// Throws if the command got `--json`, which has no meaning for a tool that returns only a file.
    func rejectJSON() throws {
        guard !output.json else {
            throw ValidationError("The result is a file, so --json isn't available. Use --output to say where it goes.")
        }
    }
}
