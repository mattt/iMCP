import Foundation

/// An argument of a tool call that the tool can't use.
///
/// The server reports a tool's error by interpolating it,
/// so the error describes itself with its readable message.
enum ArgumentError: LocalizedError, CustomStringConvertible {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message):
            return "Invalid argument: \(message)"
        }
    }

    var description: String { errorDescription! }
}

/// Reads the optional arguments of a tool call.
///
/// Each method returns `nil` when the argument is absent or null,
/// and throws an error that names the argument when its value is wrong,
/// so that a tool never ignores a filter that the caller asked for.
extension [String: Value] {
    func string(_ name: String) throws -> String? {
        try argument(name, as: \.stringValue)
    }

    func bool(_ name: String) throws -> Bool? {
        try argument(name, as: \.boolValue)
    }

    /// An integer, or a number with a zero fraction, which JSON Schema also counts as an integer.
    func integer(_ name: String) throws -> Int? {
        try argument(name) { $0.intValue ?? $0.doubleValue.flatMap(Int.init(exactly:)) }
    }

    func strings(_ name: String) throws -> [String]? {
        guard let value = self[name], !value.isNull else { return nil }
        let strings = value.arrayValue?.map(\.stringValue)
        guard let strings, !strings.contains(nil) else {
            throw ArgumentError.invalid("\(name) must be an array of strings")
        }
        return strings.compactMap(\.self)
    }

    func date(_ name: String) throws -> (date: Date, isDateOnly: Bool)? {
        guard let string = try string(name) else { return nil }
        guard let date = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: string) else {
            throw ArgumentError.invalid("\(name) must be an ISO 8601 date")
        }
        return date
    }

    private func argument<T>(_ name: String, as transform: (Value) -> T?) throws -> T? {
        guard let value = self[name], !value.isNull else { return nil }
        guard let result = transform(value) else {
            throw ArgumentError.invalid("\(name) has the wrong type")
        }
        return result
    }
}
