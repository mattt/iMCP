import Darwin
import Foundation

/// What a command uses of the system, so that tests can replace it.
struct CommandEnvironment {
    var variables: [String: String]
    var isOutputTerminal: Bool
    var isInputTerminal: Bool
    /// The width of the terminal in columns, or `nil` when standard output isn't one.
    var terminalWidth: Int?
    /// Writes to standard output.
    var write: (Data) throws -> Void
    /// Writes to standard error.
    var writeError: (Data) -> Void
    /// Reads standard input to its end.
    var readInput: () throws -> Data
    /// Reads one line from standard input, without its newline.
    var readLine: () -> String?
    /// Opens a connection to the app, after checking the app's code signature.
    var connect: () throws -> Int32
    /// Where `imcp auth login` keeps the credential.
    var credentials: any CredentialStore

    /// The environment that commands run in. Tests set it.
    static var current = system

    static var system: CommandEnvironment {
        var size = winsize()
        let isOutputTerminal = isatty(STDOUT_FILENO) == 1
        let hasSize = isOutputTerminal && ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0
        return CommandEnvironment(
            variables: ProcessInfo.processInfo.environment,
            isOutputTerminal: isOutputTerminal,
            isInputTerminal: isatty(STDIN_FILENO) == 1,
            terminalWidth: hasSize ? Int(size.ws_col) : nil,
            write: { try FileHandle.standardOutput.write(contentsOf: $0) },
            writeError: { try? FileHandle.standardError.write(contentsOf: $0) },
            readInput: { try FileHandle.standardInput.readToEnd() ?? Data() },
            readLine: { Swift.readLine() },
            connect: {
                try LocalSocket.connect(
                    toFirstOf: LocalSocket.clientPaths(),
                    requiring: CodeRequirement.server
                ).descriptor
            },
            credentials: KeychainCredentialStore()
        )
    }

    /// How to print text on standard output.
    var textStyle: TextStyle {
        let isPlain = variables["NO_COLOR"].map { !$0.isEmpty } ?? false
        return TextStyle(
            usesColor: isOutputTerminal && !isPlain && variables["TERM"] != "dumb",
            width: isOutputTerminal && variables["TERM"] != "dumb" ? terminalWidth : nil
        )
    }

    /// Prints a line on standard output.
    func printLine(_ line: String) throws {
        try write(Data((line + "\n").utf8))
    }

    /// Prints a message for the person on standard error.
    func printMessage(_ message: String) {
        writeError(Data((TextStyle.printable(message) + "\n").utf8))
    }

    /// Reads the file at `path`, or standard input for `-`.
    func readFile(_ path: String) throws -> Data {
        do {
            return path == "-" ? try readInput() : try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw CommandFailure(code: .failure, message: "Couldn't read \(path): \(error.localizedDescription)")
        }
    }
}
