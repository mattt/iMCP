/// A text format for lists whose commands choose what to show of each element:
/// one line for each element, in columns on a terminal.
enum ColumnText {
    /// The narrowest that a column gets when lines are too long for the terminal.
    private static let minimumWidth = 8

    /// Returns one line for each row, or an empty string after a message if there are none.
    ///
    /// The first column is the element's name.
    /// The last one is its identifier, which is never cut, because other commands take it.
    static func format(_ rows: [[String]], style: TextStyle) -> String {
        guard !rows.isEmpty else {
            // `printResult` says this only for the lists that `GenericText` knows.
            CommandEnvironment.current.printMessage("No results.")
            return ""
        }
        let rows = rows.map { $0.map(TextStyle.singleLine) }
        guard let width = style.width else {
            return rows.map { $0.filter { !$0.isEmpty }.joined(separator: "  ") }.joined(separator: "\n")
        }
        let widths = columnWidths(of: rows, fitting: width)
        return rows.map { row in
            var line = ""
            // Spaces that a later column needs, so that no line ends with spaces.
            var padding = 0
            for (index, text) in row.enumerated() where widths[index] > 0 {
                // Cut the text before adding color, so that a cut never splits an escape sequence.
                let text = TextStyle.truncated(text, to: widths[index])
                if !text.isEmpty {
                    line += String(repeating: " ", count: padding) + (index == 0 ? style.bold(text) : text)
                    padding = 0
                }
                padding += widths[index] - text.count + 2
            }
            return line
        }.joined(separator: "\n")
    }

    /// Returns the width of each column, after making the widest ones narrower until a line fits.
    private static func columnWidths(of rows: [[String]], fitting width: Int) -> [Int] {
        var widths = [Int](repeating: 0, count: rows.map(\.count).max() ?? 0)
        for row in rows {
            for (index, text) in row.enumerated() { widths[index] = max(widths[index], text.count) }
        }
        let gaps = max(widths.count { $0 > 0 } - 1, 0) * 2
        while widths.reduce(gaps, +) > width,
            let widest = widths.indices.dropLast().max(by: { widths[$0] < widths[$1] }),
            widths[widest] > minimumWidth
        {
            widths[widest] -= 1
        }
        return widths
    }

    /// Says how to get the next page, if there is one.
    static func printNextPage(flag: String, value: JSONText?) {
        guard let value = value?.scalarText else { return }
        CommandEnvironment.current.printMessage("There are more results. Add \(flag) \(value) to see them.")
    }
}
