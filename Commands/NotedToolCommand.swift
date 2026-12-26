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

/// A list whose identifiers a person can copy: one line for each element, with its name, the rest, and its identifier.
///
/// An element without a name has its identifier first, in the place of the name.
///
/// ``GenericText`` cuts whatever doesn't fit the terminal. This cuts the name and the details, and never the identifier.
enum IdentifiedText {
    /// The fewest columns to give to a name, or to details.
    private static let minimumWidth = 12

    /// - Parameters:
    ///   - key: The key of the identifier.
    ///   - nameKeys: The keys that can name an element, in order of preference.
    ///   - omitted: The keys to leave out.
    static func list(
        _ elements: [JSONText],
        key: String,
        nameKeys: [String] = GenericText.nameKeys,
        omitting omitted: Set<String> = [],
        style: TextStyle
    ) -> String {
        let rows = elements.map { element -> (name: String, id: String, details: String) in
            let nameKey = nameKeys.first { element[$0]?.scalarText?.isEmpty == false }
            let name = nameKey.flatMap { element[$0]?.scalarText } ?? ""
            var rest: [JSONText.Member] = []
            if case .object(let members) = element {
                rest = members.filter { $0.key != key && $0.key != nameKey && !omitted.contains($0.key) }
            }
            return (
                TextStyle.singleLine(name), printableLine(element[key]?.scalarText ?? ""),
                rest.compactMap(detail).joined(separator: "  ")
            )
        }
        guard let width = style.width else {
            return rows.map { row in
                (row.name.isEmpty ? [row.id, row.details] : [row.name, row.details, row.id]).filter { !$0.isEmpty }
                    .joined(separator: "  ")
            }.joined(separator: "\n")
        }
        let idWidth = rows.map(\.id.count).max() ?? 0
        let longestName = rows.map(\.name.count).max() ?? 0
        let nameWidth = min(longestName, max(width - idWidth - 2, minimumWidth))
        let detailWidth = width - idWidth - 2 - (nameWidth > 0 ? nameWidth + 2 : 0)
        let showsDetails = detailWidth >= minimumWidth
        let shownDetails = rows.map { showsDetails ? TextStyle.truncated($0.details, to: detailWidth) : "" }
        let shownWidth = shownDetails.map(\.count).max() ?? 0
        return zip(rows, shownDetails).map { row, details in
            func padded(_ text: String, to width: Int) -> String {
                text + String(repeating: " ", count: max(width - text.count, 0) + 2)
            }
            guard nameWidth > 0 else {
                return details.isEmpty ? style.bold(row.id) : style.bold(padded(row.id, to: idWidth)) + details
            }
            let name = TextStyle.truncated(row.name, to: nameWidth)
            let start = style.bold(name) + String(repeating: " ", count: nameWidth - name.count + 2)
            return start + (shownWidth > 0 ? padded(details, to: shownWidth) : "") + row.id
        }.joined(separator: "\n")
    }

    /// Returns `text` as one printable line that keeps its spaces, because they can be part of a path.
    static func printableLine(_ text: String) -> String {
        TextStyle.printable(text).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
    }

    /// Returns a member as `key: value`, with the number of elements for a list of things without names.
    private static func detail(_ member: JSONText.Member) -> String? {
        if case .string(let text) = member.value,
            text.wholeMatch(of: #/\d{4}-\d{2}-\d{2}T[\d:.]+(?:Z|[+-]\d{2}:?\d{2})/#) != nil
        {
            return "\(TextStyle.singleLine(member.key)): \(LocalTime.text(text))"
        }
        let hasNoName = { (element: JSONText) in
            element.scalarText == nil && !GenericText.nameKeys.contains { element[$0]?.scalarText != nil }
        }
        if let elements = member.value.elements, elements.contains(where: hasNoName) {
            return "\(TextStyle.singleLine(member.key)): \(elements.count)"
        }
        let text = GenericText.list([.object([.init(key: member.key, value: member.value)])], style: .plain)
        guard !text.isEmpty else { return nil }
        // The generic format shows a name without its key.
        return GenericText.nameKeys.contains(member.key) && member.value.scalarText != nil
            ? "\(TextStyle.singleLine(member.key)): \(text)" : text
    }
}
