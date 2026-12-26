import ArgumentParser

/// A command that says something on standard error after its result, such as how to get the next page,
/// that can fail in part, or that reads its input from a file.
protocol NotedToolCommand: ToolCommand {
    /// Returns what to say after the text of `result`. The default is nothing.
    /// `--json` leaves it out, because the JSON has it.
    static func notes(for result: JSONText) -> [String]

    /// Returns the failure to exit with after printing a result that isn't a tool error,
    /// or `nil`, the default, if all went well.
    static func failure(in result: JSONText) -> CommandFailure?
}

extension NotedToolCommand {
    static func notes(for result: JSONText) -> [String] { [] }
    static func failure(in result: JSONText) -> CommandFailure? { nil }

    /// Does what ``ToolCommand`` does, with three differences:
    /// notes follow the text, a result can be a failure in part,
    /// and a file that `call()` can't read is reported like any other failure.
    func run() throws {
        try reportingFailures { environment in
            let call = try self.call()
            let result = try ToolSession(environment: environment).call(call)
            try result.throwIfError()
            try environment.printResult(result, asJSON: output.json, text: Self.text)
            guard let value = try? JSONText(parsing: result.text) else { return }
            if !output.json {
                Self.notes(for: value).forEach(environment.printMessage)
                if let note = (self as? any LimitedToolCommand)?.limitNote(for: value) {
                    environment.printMessage(note)
                }
            }
            if let failure = Self.failure(in: value) { throw failure }
        }
    }
}

/// A command whose tool stops at a limit and doesn't say whether there is more.
protocol LimitedToolCommand: NotedToolCommand {
    var limit: Int? { get }

    /// The limit that the tool uses without the flag.
    static var defaultLimit: Int { get }

    /// The largest limit that the tool takes, or `nil` if it has none.
    static var maximumLimit: Int? { get }

    /// Returns the number of results that the limit counts.
    static func count(in result: JSONText) -> Int
}

extension LimitedToolCommand {
    static var maximumLimit: Int? { nil }

    /// Says that the result can be a part of what there is, if it has as many elements as the limit allows.
    func limitNote(for result: JSONText) -> String? {
        let limit = limit ?? Self.defaultLimit
        let count = Self.count(in: result)
        guard count > 0, count >= limit else { return nil }
        let note = "There can be more results, because the limit is \(limit)."
        if let maximum = Self.maximumLimit, limit >= maximum { return note }
        return note + " Use a larger --limit to see them."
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
    /// Throws if the person asks for JSON, which a command whose result is a file doesn't have.
    func refuseJSON() throws {
        guard !output.json else { throw ValidationError("The result is a file, so this command has no --json.") }
    }
}
