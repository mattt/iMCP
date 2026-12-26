import ArgumentParser
import Foundation
import MCP

/// The text that the Calendar, Reminders, Contacts, and Notes commands print.
enum OrganizerText {
    // MARK: - Lists

    /// One line of a list: a name, some details, and the identifier that other commands take.
    struct Row {
        var name: String
        /// A date and time, which is never cut.
        var when: String?
        var details: [String?] = []
        /// The identifier, which is never cut.
        var id: String?
    }

    /// The least width that a name and a detail keep when a line is cut.
    private static let minimumNameWidth = 16
    private static let minimumDetailWidth = 8

    /// Returns one line for each row, or an empty string for none.
    ///
    /// On a terminal, the columns are aligned.
    /// If the lines are too long, the name is cut first, and then the details from the last to the first.
    /// If they would be too long even then, nothing is cut, and the terminal wraps them.
    static func list(_ rows: [Row], style: TextStyle) -> String {
        let cells = rows.map { row in
            ([row.name, row.when] + row.details + [row.id]).map { TextStyle.singleLine($0 ?? "") }
        }
        guard let width = style.width else {
            return cells.map { $0.filter { !$0.isEmpty }.joined(separator: "  ") }.joined(separator: "\n")
        }

        // Every row of a list has the same number of details.
        let count = cells.map(\.count).max() ?? 0
        let natural = (0 ..< count).map { column in cells.map { $0[column].count }.max() ?? 0 }
        var widths = natural
        var excess = natural.reduce(0, +) + 2 * natural.dropFirst().count { $0 > 0 } - width
        let details = 2 ..< max(count - 1, 2)
        for column in [0] + details.reversed() where excess > 0 && column < count {
            let minimum = column == 0 ? minimumNameWidth : minimumDetailWidth
            let cut = min(excess, max(widths[column] - minimum, 0))
            widths[column] -= cut
            excess -= cut
        }
        if excess > 0 { widths = natural }

        return cells.map { cells in
            // Pad the text before adding color, because color has no width.
            let columns = zip(cells, widths).enumerated().filter { $0.offset == 0 || $0.element.1 > 0 }
            let last = columns.last { !$0.element.0.isEmpty }?.offset ?? 0
            return columns.filter { $0.offset <= last }.map { offset, column in
                let text = TextStyle.truncated(column.0, to: column.1)
                let padding = offset == last ? "" : String(repeating: " ", count: column.1 - text.count + 2)
                return (offset == 0 ? style.bold(text) : text) + padding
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
    /// Nothing is cut, because this is where a person looks for the whole of something.
    ///
    /// - Parameter shown: The object's keys that `first` shows in its own form.
    static func object(
        _ object: JSONText,
        first: [(String, String?)],
        shown: Set<String>,
        style: TextStyle
    ) -> String {
        let style = TextStyle(usesColor: style.usesColor)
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

    /// Throws a usage error for a page that a tool would ignore or change.
    static func validatePage(limit: Int?, offset: Int? = nil) throws {
        guard limit.map({ $0 >= 1 }) ?? true else { throw ValidationError("--limit must be at least 1.") }
        guard offset.map({ $0 >= 0 }) ?? true else { throw ValidationError("--offset can't be negative.") }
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
