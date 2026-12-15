/// Matches a phone number in a SQL query by its digits alone, whatever its formatting.
enum PhoneNumberMatch {
    private static let formatting: [Character] = ["+", "-", " ", "(", ")", "."]

    /// The digits of a filter that reads as a phone number:
    /// at least three digits, and nothing but digits and phone formatting.
    static func digits(of text: String) -> String? {
        let digits = text.filter { $0.isASCII && $0.isNumber }
        guard digits.count >= 3,
            text.allSatisfy({ ($0.isASCII && $0.isNumber) || formatting.contains($0) })
        else { return nil }
        return digits
    }

    /// A SQL expression for a column's value with phone formatting removed.
    static func digitsExpression(for column: String) -> String {
        formatting.reduce(column) { expression, character in
            "REPLACE(\(expression), '\(character)', '')"
        }
    }
}
