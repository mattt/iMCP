import ArgumentParser
import Foundation
import MCP

/// The text that the Calendar, Reminders, Contacts, and Notes commands print.
enum OrganizerText {
    // MARK: - Lists

    /// One line of a list: a name, some details, and the identifier that other commands take.
    struct Row {
        var name: String
        var details: [String?] = []
        var id: String?
    }

    /// The least width that a name and a detail keep when a line is cut.
    private static let minimumNameWidth = 16
    private static let minimumDetailWidth = 8

    /// Returns one line for each row, or an empty string for none.
    ///
    /// On a terminal, the names and details are aligned, and cut when a line is too long.
    /// The identifier is never cut, because it's what the other commands need.
    static func list(_ rows: [Row], style: TextStyle) -> String {
        let cells = rows.map { row in
            ([row.name] + row.details).map { TextStyle.singleLine($0 ?? "") }
        }
        let ids = rows.map { TextStyle.singleLine($0.id ?? "") }
        guard let width = style.width else {
            return zip(cells, ids).map { cells, id in
                (cells + [id]).filter { !$0.isEmpty }.joined(separator: "  ")
            }.joined(separator: "\n")
        }

        let columnCount = cells.map(\.count).max() ?? 0
        var widths = (0 ..< columnCount).map { column in
            cells.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0
        }
        let gaps = 2 * widths.dropFirst().count { $0 > 0 }
        let idWidth = ids.map(\.count).max().map { $0 > 0 ? $0 + 2 : 0 } ?? 0
        var excess = widths.reduce(gaps + idWidth, +) - width
        for column in widths.indices where excess > 0 {
            let minimum = column == 0 ? minimumNameWidth : minimumDetailWidth
            let cut = min(excess, max(widths[column] - minimum, 0))
            widths[column] -= cut
            excess -= cut
        }

        return zip(cells, ids).map { cells, id in
            // Pad the text before adding color, because color has no width.
            var columns: [(text: String, padding: Int)] = []
            for (column, width) in widths.enumerated() where column == 0 || width > 0 {
                let text = TextStyle.truncated(column < cells.count ? cells[column] : "", to: width)
                columns.append((column == 0 ? style.bold(text) : text, width - text.count))
            }
            if !id.isEmpty { columns.append((id, 0)) }
            while columns.count > 1, columns.last?.text.isEmpty == true { columns.removeLast() }
            return columns.enumerated().map { index, column in
                index == columns.count - 1
                    ? column.text : column.text + String(repeating: " ", count: column.padding + 2)
            }.joined()
        }.joined(separator: "\n")
    }

    /// Prints a message on standard error next to a list, such as how to get the next page.
    ///
    /// `ToolCommand` has no place for one: it prints "No results." only for an array and an `@graph`.
    static func note(_ message: String) {
        CommandEnvironment.current.printMessage(message)
    }

    /// Returns ``list(_:style:)``, and says so when a list that `ToolCommand` doesn't recognize is empty.
    static func wrappedList(_ rows: [Row], style: TextStyle) -> String {
        if rows.isEmpty { note("No results.") }
        return list(rows, style: style)
    }

    // MARK: - Objects

    /// Returns `key: value` lines for an object: `first` in its order, and then the object's other members.
    ///
    /// - Parameter shown: The object's keys that `first` shows in its own form.
    static func object(
        _ object: JSONText,
        first: [(String, String?)],
        shown: Set<String>,
        style: TextStyle
    ) -> String {
        guard case .object(let members) = object else { return GenericText.format(object, style: style) }
        let leading = first.compactMap { key, value -> JSONText.Member? in
            guard let value, !value.isEmpty else { return nil }
            return JSONText.Member(key: key, value: .string(value))
        }
        return GenericText.format(.object(leading + members.filter { !shown.contains($0.key) }), style: style)
    }

    // MARK: - Dates

    /// Returns a date from a tool as `2026-12-26` or `2026-12-26 09:30`, in local time.
    static func date(_ text: String, timeZone: TimeZone = .current) -> String {
        let (day, time) = dayAndTime(text, timeZone: timeZone)
        return time.map { "\(day) \($0)" } ?? day
    }

    /// Returns the day and time in `text`, or `text` itself as the day if it isn't a date.
    static func dayAndTime(_ text: String, timeZone: TimeZone = .current) -> (day: String, time: String?) {
        // A date without a zone is in local time already.
        if let match = text.wholeMatch(of: #/(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?)?/#) {
            return (String(match.1), match.2.map(String.init))
        }
        guard
            let date = (try? Date(text, strategy: .iso8601))
                ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        else { return (text, nil) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return (
            String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
            String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        )
    }
}

/// How the Calendar, Reminders, Contacts, and Notes commands turn flags into a tool's arguments.
enum OrganizerInput {
    /// Returns the value for a property that a person clears with an empty string,
    /// or `nil` to leave the property out.
    static func clearable(_ text: String?) -> Value? {
        text.map { $0.isEmpty ? Value.null : .string($0) }
    }

    /// Returns JSON's null for a flag that clears a property, or `nil` to leave the property out.
    ///
    /// `Value` takes the literal `nil` as JSON's null, so `flag ? Value.null : nil` clears the property either way.
    static func null(if isCleared: Bool) -> Value? {
        isCleared ? .some(Value.null) : .none
    }

    /// Returns a recurrence rule from a flag: an object if it's written as JSON, or else the tool's short form.
    static func recurrence(_ text: String) throws -> Value {
        guard text.drop(while: \.isWhitespace).first == "{" else { return .string(text) }
        guard let value = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) else {
            throw ValidationError("The value of --recurrence isn't valid JSON.")
        }
        return value
    }

    /// Returns the alarms in the input file, which must be an array, or `nil` without the flag.
    static func alarms(_ input: InputOptions) throws -> Value? {
        guard let value = try input.value() else { return nil }
        guard case .array = value else {
            throw ValidationError("The input isn't a JSON array of alarms.")
        }
        return value
    }

    /// Returns `call`, or throws a usage error if it would change nothing.
    ///
    /// - Parameter selectors: The properties that say what to change, and not how.
    static func requiringChange(_ call: ToolCall, besides selectors: Set<String>) throws -> ToolCall {
        guard call.arguments.keys.contains(where: { !selectors.contains($0) }) else {
            throw ValidationError("Give at least one property to change.")
        }
        return call
    }
}
