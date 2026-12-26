import Foundation

/// A JSON value that keeps the order of an object's keys and the text of its numbers,
/// so that `imcp` prints a tool's result as the tool wrote it.
indirect enum JSONText: Equatable {
    case null
    case bool(Bool)
    /// A number, as it's written in the source.
    case number(String)
    case string(String)
    case array([JSONText])
    case object([Member])

    struct Member: Equatable {
        var key: String
        var value: JSONText
    }

    struct SyntaxError: Error, Equatable {
        var offset: Int
    }

    /// Parses one JSON value.
    init(parsing text: String) throws {
        var parser = Parser(bytes: Array(text.utf8))
        self = try parser.parseDocument()
    }

    /// The value for `key` in an object, or `nil`.
    subscript(key: String) -> JSONText? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    /// The text of a string, a number, or a Boolean value, or `nil` for any other value.
    var scalarText: String? {
        switch self {
        case .string(let string): string
        case .number(let number): number
        case .bool(let bool): bool ? "true" : "false"
        case .null, .array, .object: nil
        }
    }

    var elements: [JSONText]? {
        guard case .array(let elements) = self else { return nil }
        return elements
    }

    /// The value as JSON with two-space indentation.
    func prettyPrinted(indentation: String = "") -> String {
        let inner = indentation + "  "
        switch self {
        case .null: return "null"
        case .bool(let bool): return bool ? "true" : "false"
        case .number(let number): return number
        case .string(let string): return Self.quoted(string)
        case .array(let elements):
            guard !elements.isEmpty else { return "[]" }
            let lines = elements.map { inner + $0.prettyPrinted(indentation: inner) }
            return "[\n" + lines.joined(separator: ",\n") + "\n\(indentation)]"
        case .object(let members):
            guard !members.isEmpty else { return "{}" }
            let lines = members.map {
                "\(inner)\(Self.quoted($0.key)): \($0.value.prettyPrinted(indentation: inner))"
            }
            return "{\n" + lines.joined(separator: ",\n") + "\n\(indentation)}"
        }
    }

    /// Returns `string` as a JSON string, with control characters escaped.
    static func quoted(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case _ where scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value):
                result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    private struct Parser {
        /// Deeper values than this fail, so that a result can't exhaust the stack.
        static let maximumDepth = 512

        let bytes: [UInt8]
        var index = 0

        var error: SyntaxError { SyntaxError(offset: index) }

        mutating func parseDocument() throws -> JSONText {
            let value = try parseValue(depth: 0)
            skipWhitespace()
            guard index == bytes.count else { throw error }
            return value
        }

        mutating func skipWhitespace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func consume(_ character: Unicode.Scalar) -> Bool {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: character) else { return false }
            index += 1
            return true
        }

        mutating func consume(word: String) -> Bool {
            let word = Array(word.utf8)
            guard bytes[index...].starts(with: word) else { return false }
            index += word.count
            return true
        }

        mutating func parseValue(depth: Int) throws -> JSONText {
            guard depth < Self.maximumDepth else { throw error }
            skipWhitespace()
            guard index < bytes.count else { throw error }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var members: [Member] = []
                if consume("}") { return .object(members) }
                repeat {
                    skipWhitespace()
                    let key = try parseString()
                    guard consume(":") else { throw error }
                    members.append(Member(key: key, value: try parseValue(depth: depth + 1)))
                } while consume(",")
                guard consume("}") else { throw error }
                return .object(members)
            case UInt8(ascii: "["):
                index += 1
                var elements: [JSONText] = []
                if consume("]") { return .array(elements) }
                repeat { elements.append(try parseValue(depth: depth + 1)) } while consume(",")
                guard consume("]") else { throw error }
                return .array(elements)
            case UInt8(ascii: "\""): return .string(try parseString())
            case UInt8(ascii: "t") where consume(word: "true"): return .bool(true)
            case UInt8(ascii: "f") where consume(word: "false"): return .bool(false)
            case UInt8(ascii: "n") where consume(word: "null"): return .null
            default: return .number(try parseNumber())
            }
        }

        mutating func parseNumber() throws -> String {
            let start = index
            while index < bytes.count, "+-.0123456789eE".utf8.contains(bytes[index]) { index += 1 }
            let text = String(decoding: bytes[start ..< index], as: UTF8.self)
            guard text.wholeMatch(of: #/-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/#) != nil else {
                index = start
                throw error
            }
            return text
        }

        mutating func parseString() throws -> String {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw error }
            let start = index
            index += 1
            var hasEscape = false
            while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                guard bytes[index] >= 0x20 else { throw error }
                if bytes[index] == UInt8(ascii: "\\") {
                    hasEscape = true
                    index += 1
                }
                index += 1
            }
            guard index < bytes.count else { throw error }
            index += 1
            guard hasEscape else { return String(decoding: bytes[(start + 1) ..< (index - 1)], as: UTF8.self) }
            // Foundation decodes the escapes, including surrogate pairs.
            guard let string = try? JSONDecoder().decode(String.self, from: Data(bytes[start ..< index])) else {
                index = start
                throw error
            }
            return string
        }
    }
}
