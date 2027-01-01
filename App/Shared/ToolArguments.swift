import Foundation

/// An argument of a tool call that the tool can't use.
///
/// The server reports a tool's error by its `errorDescription`,
/// and the error describes itself with the same message.
enum ArgumentError: ClientReadableError, CustomStringConvertible {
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
    /// Throws if there's an argument that isn't in `allowed`.
    ///
    /// The schemas declare `additionalProperties: false`, but nothing enforces them,
    /// so without this check a tool would ignore part of what the caller asked for.
    func rejectUnknownKeys(allowed: Set<String>) throws {
        if let unknown = keys.filter({ !allowed.contains($0) }).min() {
            throw ArgumentError.invalid("unknown property \"\(unknown)\"")
        }
    }

    func string(_ name: String) throws -> String? {
        try argument(name, as: \.stringValue)
    }

    /// One of `values`, which are in lowercase. The argument can be in any case.
    func string(_ name: String, oneOf values: [String]) throws -> String? {
        guard let string = try string(name)?.lowercased() else { return nil }
        guard values.contains(string) else {
            throw ArgumentError.invalid("\(name) must be one of: \(values.joined(separator: ", "))")
        }
        return string
    }

    func bool(_ name: String) throws -> Bool? {
        try argument(name, as: \.boolValue)
    }

    /// An integer, or a number with a zero fraction, which JSON Schema also counts as an integer.
    func integer(_ name: String) throws -> Int? {
        try argument(name) { $0.intValue ?? $0.doubleValue.flatMap(Int.init(exactly:)) }
    }

    /// An integer that fits in 32 bits without a sign, such as the ID of a window.
    func unsignedInteger32(_ name: String) throws -> UInt32? {
        guard let integer = try integer(name) else { return nil }
        guard let result = UInt32(exactly: integer) else {
            throw ArgumentError.invalid("\(name) must be from 0 to \(UInt32.max)")
        }
        return result
    }

    /// A number. JSON doesn't tell `44` from `44.0`, so a whole number arrives as an integer.
    func number(_ name: String, in range: ClosedRange<Double>? = nil) throws -> Double? {
        let number = try argument(name) { $0.doubleValue ?? $0.intValue.map(Double.init) }
        if let number, let range, !range.contains(number) {
            throw ArgumentError.invalid(
                "\(name) must be from \(range.lowerBound.argumentText) to \(range.upperBound.argumentText)"
            )
        }
        return number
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

extension Double {
    /// The number as an error gives it, which is the same in every locale.
    var argumentText: String {
        formatted(.number.locale(Locale(identifier: "en_US_POSIX")))
    }
}
