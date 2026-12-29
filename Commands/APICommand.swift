import ArgumentParser
import Foundation
import MCP

/// `imcp api`: any tool, by its name.
struct APICommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "api",
        abstract: "Call any iMCP tool by its name, and print the JSON that it returns.",
        discussion: """
            Examples:
              imcp api calendars_list
              imcp api weather_daily -F latitude=45.5 -F longitude=-122.6 -F days=3
              echo '{"sound":"Ping"}' | imcp api utilities_beep --input -

            A value after -F that is true, false, null, or a number is sent as that type,
            and any other value as a string. For an object or an array, use --input.
            A field replaces the same property of --input.
            """
    )

    @Argument(help: "The tool's name.")
    var tool: String

    @Option(
        name: [.customShort("F"), .customLong("field")],
        help: ArgumentHelp("Add an argument. Repeat the flag for more.", valueName: "key=value")
    )
    var fields: [String] = []

    @OptionGroup var input: InputOptions
    @OptionGroup var file: FileOptions

    func validate() throws {
        for field in fields where field.firstIndex(of: "=") ?? field.startIndex == field.startIndex {
            throw ValidationError("The field \"\(field)\" isn't in the form key=value.")
        }
    }

    func call() throws -> ToolCall {
        var arguments: [String: Value] = [:]
        if let value = try input.value() {
            guard case .object(let object) = value else {
                throw ValidationError("The input isn't a JSON object.")
            }
            arguments = object
        }
        for field in fields {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            arguments[String(parts[0])] = Self.value(from: String(parts[1]))
        }
        return ToolCall(tool: tool, arguments: arguments)
    }

    /// Returns `text` as a Boolean value, null, or a number if it's written as one in JSON, or else as a string.
    static func value(from text: String) -> Value {
        switch try? JSONText(parsing: text) {
        case .null: return .null
        case .bool(let bool): return .bool(bool)
        case .number(let number):
            if let int = Int(number) { return .int(int) }
            // A number that a Double can't hold, such as 1e999, stays a string.
            return Double(number).flatMap { $0.isFinite ? .double($0) : nil } ?? .string(text)
        default: return .string(text)
        }
    }

    func run() throws {
        try reportingFailures { environment in
            let call = try call()
            try file.checkPath()
            let session = try ToolSession(environment: environment)
            // The app deletes the files that a result refers to when the session closes.
            try withExtendedLifetime(session) {
                let result = try session.call(call)
                try result.throwIfError()
                if try file.write(result, environment: environment) { return }
                try environment.printResult(result, asJSON: true) { value, _ in value.prettyPrinted() }
            }
        }
    }
}
