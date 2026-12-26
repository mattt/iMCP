/// A text format for lists whose commands choose what to show of each element:
/// one line for each element, in columns on a terminal.
enum ColumnText {
    /// The narrowest that a column gets when lines are too long for the terminal.
    private static let minimumWidth = 8

    /// Returns one line for each row. The first column is the element's name.
    ///
    /// - Parameter cutting: How many columns, from the first, can be cut to fit the terminal.
    ///   The others stay whole, because a part of a date or of an identifier is no use.
    static func format(_ rows: [[String]], cutting: Int = 1, style: TextStyle) -> String {
        let rows = rows.map { $0.map(TextStyle.singleLine) }
        guard let width = style.width else {
            return rows.map { $0.filter { !$0.isEmpty }.joined(separator: "  ") }.joined(separator: "\n")
        }
        let widths = columnWidths(of: rows, cutting: cutting, fitting: width)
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

    /// Returns the width of each column, after making the widest ones that can be cut narrower until a line fits.
    private static func columnWidths(of rows: [[String]], cutting: Int, fitting width: Int) -> [Int] {
        var widths = [Int](repeating: 0, count: rows.map(\.count).max() ?? 0)
        for row in rows {
            for (index, text) in row.enumerated() { widths[index] = max(widths[index], text.count) }
        }
        let gaps = max(widths.count { $0 > 0 } - 1, 0) * 2
        while widths.reduce(gaps, +) > width,
            let widest = widths.indices.prefix(cutting).max(by: { widths[$0] < widths[$1] }),
            widths[widest] > minimumWidth
        {
            widths[widest] -= 1
        }
        return widths
    }
}
