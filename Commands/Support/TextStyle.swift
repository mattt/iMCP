import Foundation

/// How to print text: with color on a terminal, and cut to its width.
struct TextStyle: Equatable {
    var usesColor = false
    /// The width that lines are aligned in and cut to, or `nil` to print them whole.
    var width: Int?

    static let plain = TextStyle()

    func bold(_ text: String) -> String {
        usesColor ? "\u{1B}[1m\(text)\u{1B}[0m" : text
    }

    /// Returns `text` without control characters, except newlines and tabs.
    ///
    /// Results hold text that other people wrote, such as a message or an event's title,
    /// which must not send control sequences to the terminal.
    static func printable(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isUnprintable) else { return text }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: text.unicodeScalars.filter { !isUnprintable($0) })
        return String(result)
    }

    private static func isUnprintable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\n", "\t": return false
        // Bidirectional controls can make a line read as something else.
        case "\u{202A}" ... "\u{202E}", "\u{2066}" ... "\u{2069}": return true
        default: return scalar.properties.generalCategory == .control
        }
    }

    /// Returns `text` as one printable line.
    static func singleLine(_ text: String) -> String {
        printable(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Returns `text` cut to `width` characters, with an ellipsis if anything was cut.
    static func truncated(_ text: String, to width: Int) -> String {
        text.count <= width ? text : String(text.prefix(max(width - 1, 0))) + "…"
    }
}

/// The text format that commands use unless they have their own:
/// `key: value` lines for an object, and one line for each element of a list.
enum GenericText {
    /// The keys that name an element, in order of preference.
    static let nameKeys = ["name", "title", "headline", "subject", "summary", "text"]

    /// Returns `result` as lines of text, without a final newline.
    static func format(_ result: JSONText, style: TextStyle = .plain) -> String {
        if let elements = listElements(of: result) {
            return [list(elements, style: style), documentText(of: result, style: style)]
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }
        if case .object(let members) = result {
            return lines(for: members, style: style, indentation: "").joined(separator: "\n")
        }
        return TextStyle.printable(result.scalarText ?? "")
    }

    /// The elements of a list result: an array, or the `@graph` of a JSON-LD document.
    static func listElements(of result: JSONText) -> [JSONText]? {
        result.elements ?? result["@graph"]?.elements
    }

    /// Returns what a JSON-LD document says about its whole list, as `key: value` lines:
    /// for example, that the list was cut, or the attribution of its data.
    ///
    /// A command with a list format of its own prints this after the list.
    static func documentText(of result: JSONText, style: TextStyle) -> String {
        guard case .object(let members) = result, result["@graph"] != nil else { return "" }
        return lines(for: members.filter { $0.key != "@graph" }, style: style, indentation: "")
            .joined(separator: "\n")
    }

    /// Returns one line for each element.
    static func list(_ elements: [JSONText], style: TextStyle) -> String {
        let rows = elements.map { row(for: $0) }
        let nameWidth = style.width.map { width in min(rows.map(\.name.count).max() ?? 0, max(width / 2, 1)) }
        return rows.map { row in
            guard let width = style.width, let nameWidth else {
                return ([row.name] + row.details).filter { !$0.isEmpty }.joined(separator: "  ")
            }
            // Cut the text before adding color, so that a cut never splits an escape sequence.
            let name = TextStyle.truncated(row.name, to: nameWidth)
            let details = TextStyle.truncated(row.details.joined(separator: "  "), to: max(width - nameWidth - 2, 0))
            guard !details.isEmpty else { return style.bold(name) }
            return style.bold(name) + String(repeating: " ", count: nameWidth - name.count + 2) + details
        }.joined(separator: "\n")
    }

    private static func row(for element: JSONText) -> (name: String, details: [String]) {
        guard case .object(let members) = element else {
            return (TextStyle.singleLine(element.scalarText ?? summary(of: element) ?? ""), [])
        }
        let nameKey = nameKeys.first { element[$0]?.scalarText?.isEmpty == false }
        let name = nameKey.flatMap { element[$0]?.scalarText } ?? ""
        let details = members.compactMap { member -> String? in
            guard member.key != nameKey, !isContext(member.key), let text = summary(of: member.value) else {
                return nil
            }
            return "\(TextStyle.singleLine(member.key)): \(TextStyle.singleLine(text))"
        }
        return (TextStyle.singleLine(name), details)
    }

    /// Returns `value` in a few words, or `nil` for a value with nothing to show.
    private static func summary(of value: JSONText) -> String? {
        switch value {
        case .null: return nil
        case .bool, .number, .string: return value.scalarText
        case .array(let elements):
            guard !elements.isEmpty else { return nil }
            return elements.compactMap(summary).joined(separator: ", ")
        case .object(let members):
            if let name = nameKeys.lazy.compactMap({ value[$0]?.scalarText }).first { return name }
            let parts = members.filter { !isContext($0.key) }.compactMap { summary(of: $0.value) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
    }

    private static func lines(for members: [JSONText.Member], style: TextStyle, indentation: String) -> [String] {
        members.filter { !isContext($0.key) }.flatMap { member -> [String] in
            let key = indentation + style.bold(TextStyle.singleLine(member.key) + ":")
            let inner = indentation + "  "
            switch member.value {
            case .null: return []
            case .bool, .number, .string:
                let text = TextStyle.printable(member.value.scalarText ?? "")
                guard text.contains("\n") else { return ["\(key) \(text)"] }
                return [key] + text.split(separator: "\n", omittingEmptySubsequences: false).map { inner + $0 }
            case .array(let elements):
                guard !elements.isEmpty else { return [] }
                guard elements.contains(where: { $0.scalarText == nil }) else {
                    let text = elements.compactMap(\.scalarText).map(TextStyle.singleLine).joined(separator: ", ")
                    return ["\(key) \(text)"]
                }
                let innerStyle = TextStyle(usesColor: style.usesColor, width: style.width.map { $0 - inner.count })
                return [key] + list(elements, style: innerStyle).split(separator: "\n").map { inner + $0 }
            case .object(let members):
                let nested = lines(for: members, style: style, indentation: inner)
                return nested.isEmpty ? [] : [key] + nested
            }
        }
    }

    /// Whether a key describes the JSON-LD document and not its content.
    private static func isContext(_ key: String) -> Bool {
        key == "@context" || key == "@type"
    }
}
