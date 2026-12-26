import ArgumentParser
import Foundation

/// A tool command whose result can say more than the list or object that it holds:
/// that there is more to fetch, or that a part of the work failed.
///
/// The notes go to standard error, so that a pipe gets the result alone.
protocol NotedToolCommand: ToolCommand {
    /// Returns messages about the result for the person. `--json` leaves them out, because the JSON has them.
    static func notes(for result: JSONText) -> [String]

    /// Returns the failure to exit with after printing a result that isn't a tool error, or `nil` if all went well.
    static func failure(in result: JSONText) -> CommandFailure?
}

extension NotedToolCommand {
    static func notes(for result: JSONText) -> [String] { [] }
    static func failure(in result: JSONText) -> CommandFailure? { nil }

    func run() throws {
        let call = try call()
        try reportingFailures { environment in
            let result = try ToolSession(environment: environment).call(call)
            try result.throwIfError()
            try environment.printResult(result, asJSON: output.json, text: Self.text)
            guard let value = try? JSONText(parsing: result.text) else { return }
            if !output.json { Self.notes(for: value).forEach(environment.printMessage) }
            if let failure = Self.failure(in: value) { throw failure }
        }
    }
}

extension FileToolCommand {
    /// Throws if the person asks for JSON, which a command whose result is a file doesn't have.
    func refuseJSON() throws {
        guard !output.json else { throw ValidationError("The result is a file, so this command has no --json.") }
    }
}

/// A list whose identifiers a person can copy: one line for each element, with its name, its identifier, and the rest.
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
                [row.name, row.id, row.details].filter { !$0.isEmpty }.joined(separator: "  ")
            }.joined(separator: "\n")
        }
        let idWidth = rows.map(\.id.count).max() ?? 0
        let longestName = rows.map(\.name.count).max() ?? 0
        let nameWidth = min(longestName, max(width - idWidth - 2, minimumWidth))
        let detailWidth = width - idWidth - 2 - (nameWidth > 0 ? nameWidth + 2 : 0)
        return rows.map { row in
            var line = ""
            if nameWidth > 0 {
                let name = TextStyle.truncated(row.name, to: nameWidth)
                line = style.bold(name) + String(repeating: " ", count: nameWidth - name.count + 2)
            }
            line += nameWidth > 0 ? row.id : style.bold(row.id)
            guard !row.details.isEmpty, detailWidth >= minimumWidth else { return line }
            return line + String(repeating: " ", count: idWidth - row.id.count + 2)
                + TextStyle.truncated(row.details, to: detailWidth)
        }.joined(separator: "\n")
    }

    /// Returns `text` as one printable line that keeps its spaces, because they can be part of a path.
    static func printableLine(_ text: String) -> String {
        TextStyle.printable(text).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
    }

    /// Returns a member as `key: value`, with the number of elements for a list of things without names.
    private static func detail(_ member: JSONText.Member) -> String? {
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
