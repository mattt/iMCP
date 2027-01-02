import ArgumentParser
import Foundation
import MCP

/// One tool that a command can call, and what each of the command's inputs is called in the tool's schema.
///
/// The drift check compares this with the tools that the app has.
struct ToolUse {
    /// The tool's name.
    var tool: String
    /// The schema property for each flag, without its dashes, or positional argument.
    var properties: [String: String]
    /// Properties that the command always sends with the same value.
    var constants: [String: Value]

    init(_ tool: String, _ properties: [String: String] = [:], constants: [String: Value] = [:]) {
        self.tool = tool
        self.properties = properties
        self.constants = constants
    }

    /// Returns a call to the tool with the value of each input that isn't `nil`.
    ///
    /// - Precondition: ``properties`` has every name in `inputs`.
    func call(_ inputs: [String: (any ToolInput)?] = [:]) -> ToolCall {
        var arguments = constants
        for (name, input) in inputs {
            guard let property = properties[name] else {
                preconditionFailure("\(tool): \"\(name)\" names no property in the command's ToolUse")
            }
            guard let value = input?.toolValue else { continue }
            arguments[property] = value
        }
        return ToolCall(tool: tool, arguments: arguments)
    }
}

/// A flag's value that a command can send to a tool.
protocol ToolInput {
    /// The value to send, or `nil` to leave the property out.
    var toolValue: Value? { get }
}

extension String: ToolInput { var toolValue: Value? { .string(self) } }
extension Int: ToolInput { var toolValue: Value? { .int(self) } }
extension Double: ToolInput { var toolValue: Value? { .double(self) } }
extension Bool: ToolInput { var toolValue: Value? { .bool(self) } }
extension Value: ToolInput { var toolValue: Value? { self } }
/// A flag that repeats. A flag that isn't given leaves the property out.
extension Array: ToolInput where Element: ToolInput {
    var toolValue: Value? { isEmpty ? nil : .array(compactMap(\.toolValue)) }
}

/// The flag that every command with a result has.
struct OutputOptions: ParsableArguments {
    @Flag(name: .long, help: "Print the result as JSON.")
    var json = false
}

/// A command that calls one tool and prints the result.
///
/// A command declares ``uses`` and `call()`, and adds `@OptionGroup var output: OutputOptions`.
/// The protocol does the rest: the connection, the output, and the exit code.
protocol ToolCommand: ParsableCommand {
    /// Every tool that the command can call.
    static var uses: [ToolUse] { get }

    var output: OutputOptions { get }

    /// Returns the call for the command's flags.
    func call() throws -> ToolCall

    /// Returns a tool's result as text for a person, without a final newline.
    /// The default is ``GenericText``.
    static func text(for result: JSONText, style: TextStyle) -> String

    /// Throws a ``CommandFailure`` for a result that reports a failure as a value, such as `false`.
    /// The default accepts every result.
    static func check(_ result: JSONText) throws
}

extension ToolCommand {
    static func text(for result: JSONText, style: TextStyle) -> String {
        GenericText.format(result, style: style)
    }

    static func check(_ result: JSONText) throws {}

    /// The only tool of a command that calls one tool.
    static var use: ToolUse { uses[0] }

    func run() throws {
        try reportingFailures { environment in
            // Reading the input can fail too, so the call is made here.
            let call = try self.call()
            try call.validate()
            try prepare(environment)
            let session = try ToolSession(environment: environment)
            // The app deletes the files that a result refers to when the session closes.
            try withExtendedLifetime(session) {
                let result = try session.call(call)
                try result.throwIfError()
                if let value = try? JSONText(parsing: result.text) {
                    try Self.check(value)
                }
                try deliver(result, environment: environment)
            }
        }
    }

    /// Checks what must hold before the command calls the tool.
    fileprivate func prepare(_ environment: CommandEnvironment) throws {
        if let command = self as? any ConfirmedToolCommand {
            try command.confirm(environment)
        }
        if let command = self as? any FileToolCommand {
            try command.file.check(environment)
        }
    }

    private func deliver(_ result: ToolResult, environment: CommandEnvironment) throws {
        if let command = self as? any FileToolCommand, try command.file.write(result, environment: environment) {
            return
        }
        try result.requireNoReference()
        try environment.printResult(result, asJSON: output.json, text: Self.text)
    }
}

extension ToolCall {
    /// Throws a usage error for a number that JSON can't hold, which a flag accepts as `nan` or `inf`.
    func validate() throws {
        func isFinite(_ value: Value) -> Bool {
            switch value {
            case .double(let number): number.isFinite
            case .array(let elements): elements.allSatisfy(isFinite)
            case .object(let members): members.values.allSatisfy(isFinite)
            default: true
            }
        }
        for (property, value) in arguments where !isFinite(value) {
            throw ValidationError("The value for \(property) isn't a finite number.")
        }
    }
}

extension ToolResult {
    /// The files that the result refers to and the app deletes when the session closes.
    ///
    /// The app keeps them in the folder `Library/Caches/Photos` of its container.
    /// A URL of any other file, such as an attachment, stays valid and doesn't count.
    var temporaryFiles: [URL] {
        guard let value = try? JSONText(parsing: text) else { return [] }
        func files(in value: JSONText) -> [URL] {
            switch value {
            case .array(let elements): return elements.flatMap(files)
            case .object(let members): return members.flatMap { files(in: $0.value) }
            case .string(let string):
                guard string.hasPrefix("file://"), let url = URL(string: string),
                    url.path.contains("/Library/Caches/Photos/")
                else { return [] }
                return [url]
            case .null, .bool, .number: return []
            }
        }
        return files(in: value)
    }

    /// Throws if the result refers to a file that no longer exists when the command ends.
    func requireNoReference() throws {
        guard !temporaryFiles.isEmpty else { return }
        throw CommandFailure(
            code: .failure,
            message: "The result refers to a file that iMCP deletes when the command ends. Use -o <path> to keep it."
        )
    }

    /// Throws the tool's own message if the result is an error.
    func throwIfError() throws {
        guard isError else { return }
        throw CommandFailure(code: failureCode, message: text.isEmpty ? "The tool failed." : text)
    }

    private var failureCode: CommandExitCode {
        switch refusal {
        case .serviceOff, .toolDisabled, .writesDisabled: .turnedOff
        case .disabled: .unavailable
        case .notFound, nil: .failure
        }
    }
}

extension CommandEnvironment {
    /// Prints a result as text for a person, or as the JSON that the tool returned.
    func printResult(_ result: ToolResult, asJSON: Bool, text: (JSONText, TextStyle) -> String) throws {
        guard result.content.allSatisfy({ if case .text = $0 { true } else { false } }) else {
            throw CommandFailure(code: .failure, message: "The result is a file. Use -o to say where to write it.")
        }
        guard let value = try? JSONText(parsing: result.text) else {
            // Every tool returns JSON now. Print anything else as it is.
            return try printLine(isOutputTerminal ? TextStyle.printable(result.text) : result.text)
        }
        if asJSON {
            // A pipe gets the tool's bytes unchanged.
            return try printLine(isOutputTerminal ? value.prettyPrinted() : result.text)
        }
        let formatted = text(value, textStyle)
        if GenericText.listElements(of: value)?.isEmpty == true { printMessage("No results.") }
        guard !formatted.isEmpty else { return }
        try printLine(formatted)
    }

    /// Prints a value that `imcp` defines, as JSON.
    func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(value), as: UTF8.self)
        try printLine(isOutputTerminal ? JSONText(parsing: text).prettyPrinted() : text)
    }
}

// MARK: - Files

/// The flag of a command whose result is an image or audio.
struct FileOptions: ParsableArguments {
    @Option(
        name: [.customShort("o"), .customLong("output")],
        help: ArgumentHelp("Write the file to this path, or \"-\" for standard output.", valueName: "path")
    )
    var path: String?

    /// Throws if ``path`` can't be written, before the tool does anything.
    func checkPath() throws {
        guard let path, path != "-" else { return }
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        let isWritable: Bool
        if files.fileExists(atPath: path, isDirectory: &isDirectory) {
            isWritable = !isDirectory.boolValue && files.isWritableFile(atPath: path)
        } else {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent().path
            isWritable =
                files.fileExists(atPath: folder, isDirectory: &isDirectory)
                && isDirectory.boolValue && files.isWritableFile(atPath: folder)
        }
        guard isWritable else {
            throw CommandFailure(code: .failure, message: "Can't write to \(path). The tool didn't run.")
        }
    }

    /// Throws if the command has nowhere to write the file, before the tool does anything.
    func check(_ environment: CommandEnvironment) throws {
        try checkPath()
        guard environment.isOutputTerminal, path == nil || path == "-" else { return }
        throw CommandFailure(
            code: .failure,
            message: "The result is a file, which imcp doesn't write to a terminal. Use -o <path>."
        )
    }

    /// Writes the file in `result`, or the file that it refers to.
    /// With a path, a result that is only text goes there too, as the tool returned it.
    ///
    /// - Returns: Whether this wrote the result. If not, the caller prints it.
    func write(_ result: ToolResult, environment: CommandEnvironment) throws -> Bool {
        var files = result.content.compactMap { if case .file(let data, _) = $0 { data } else { nil } }
        if files.isEmpty {
            let references = result.temporaryFiles
            if path == nil { try result.requireNoReference() }
            files = try references.map { url in
                do {
                    return try Data(contentsOf: url)
                } catch {
                    throw CommandFailure(
                        code: .failure,
                        message: "Couldn't read the file that the tool made: \(error.localizedDescription)"
                    )
                }
            }
        }
        if files.isEmpty, path != nil, path != "-" {
            files = [Data((result.text + "\n").utf8)]
        }
        guard let data = files.first else { return false }
        guard files.count == 1 else {
            throw CommandFailure(code: .failure, message: "The tool returned \(files.count) files, not one.")
        }
        guard let path, path != "-" else {
            try check(environment)
            try environment.write(data)
            return true
        }
        do {
            // Not atomic: that replaces a symbolic link, and fails for a device such as /dev/null.
            try data.write(to: URL(fileURLWithPath: path))
        } catch {
            throw CommandFailure(code: .failure, message: "Couldn't write \(path): \(error.localizedDescription)")
        }
        environment.printMessage("Wrote \(path)")
        return true
    }
}

/// A command whose result is an image or audio.
protocol FileToolCommand: ToolCommand {
    var file: FileOptions { get }
}

// MARK: - Input

/// The flag of a command that takes structured or long input.
struct InputOptions: ParsableArguments {
    @Option(
        name: .customLong("input"),
        help: ArgumentHelp("Read the input from this file, or \"-\" for standard input.", valueName: "file")
    )
    var path: String?

    /// Returns the file's text, or `nil` without the flag.
    func text() throws -> String? {
        guard let path else { return nil }
        guard let text = String(data: try CommandEnvironment.current.readFile(path), encoding: .utf8) else {
            throw ValidationError("\(path) isn't UTF-8 text.")
        }
        return text
    }

    /// Returns the file's JSON, or `nil` without the flag.
    func value() throws -> Value? {
        guard let path, let text = try text() else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(text.utf8))
        } catch {
            throw ValidationError("\(path) isn't valid JSON.")
        }
    }
}

extension ParsableArguments {
    /// Returns the content of a file that a tool takes as data, in base64.
    ///
    /// - Parameter advice: What to do if the file is larger than the tool takes.
    func encodedFile(at path: String, ifTooLarge advice: String) throws -> String {
        var encoded = ""
        // `call()` runs before the command reports its failures, so this reports a file that can't be read.
        try reportingFailures { environment in
            let data = try environment.readFile(path)
            guard data.count <= PhotosCommand.Save.maximumDataLength else {
                throw CommandFailure(code: .failure, message: "\(path) is larger than 7 MB. \(advice)")
            }
            encoded = data.base64EncodedString()
        }
        return encoded
    }
}

// MARK: - Confirmation

/// The flag of a command that asks before it deletes something.
struct ConfirmationOptions: ParsableArguments {
    @Flag(name: [.customShort("y"), .long], help: "Don't ask before deleting.")
    var yes = false
}

/// A command that asks the person before it calls the tool.
protocol ConfirmedToolCommand: ToolCommand {
    var confirmation: ConfirmationOptions { get }
    /// The question to ask, such as `Delete the event "abc"?`.
    var question: String { get }
}

extension ConfirmedToolCommand {
    /// Asks the question on a terminal. Without one, the command needs `--yes`.
    func confirm(_ environment: CommandEnvironment) throws {
        guard !confirmation.yes else { return }
        guard environment.isInputTerminal else {
            throw CommandFailure(
                code: .failure,
                message:
                    "This command deletes something and can't ask, because standard input isn't a terminal. Use --yes."
            )
        }
        environment.writeError(Data("\(TextStyle.singleLine(question)) [y/N] ".utf8))
        let answer = environment.readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
        guard answer == "y" || answer == "yes" else {
            throw CommandFailure(code: .cancelled, message: "Cancelled.")
        }
    }
}
