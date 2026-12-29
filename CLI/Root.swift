import ArgumentParser
import Foundation

/// How the tool was started.
enum Invocation {
    /// The name that MCP clients start the stdio proxy by,
    /// a link to `imcp` in the app bundle.
    static let proxyName = "imcp-server"

    /// Whether the tool runs the stdio proxy without parsing its arguments,
    /// which it does when the last path component of its first argument is ``proxyName``.
    ///
    /// The case doesn't matter, because on most disks a client can start the tool by any spelling.
    static func isProxy(arguments: [String]) -> Bool {
        guard let name = arguments.first else { return false }
        return (name as NSString).lastPathComponent.caseInsensitiveCompare(proxyName) == .orderedSame
    }
}

/// The version that `imcp --version` prints.
enum ToolVersion {
    /// Returns the version of the app bundle that holds `executable` at `Contents/Helpers`,
    /// or `nil` when the tool runs outside an app bundle.
    static func appVersion(executable: URL?) -> String? {
        guard let executable else { return nil }
        let contents = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
            let data = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleShortVersionString"] as? String
    }

    /// Returns the line for `--version`, which says that the tool is a beta.
    static func description(appVersion: String?) -> String {
        "imcp \(appVersion ?? "(unknown version)") (beta)"
    }
}

/// The root of the `imcp` command line.
struct Root: AsyncParsableCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(
            commandName: "imcp",
            abstract: "Use the apps and data on your Mac that iMCP offers, from the command line.",
            discussion: """
                Examples:
                  imcp auth login                 Let commands connect to iMCP
                  imcp status                     See which services are on
                  imcp utilities beep             Play a sound
                  imcp api calendars_list         Call any tool by its name

                iMCP must be open, with its server turned on.
                """,
            version: ToolVersion.description(
                appVersion: ToolVersion.appVersion(executable: Bundle.main.executableURL)
            ),
            subcommands: [
                StatusCommand.self,
                AuthCommand.self,
                APICommand.self,
                MCPCommand.self,
                CompletionCommand.self,
                CheckToolsCommand.self,
                // The services, in alphabetical order.
                CalendarCommand.self,
                CaptureCommand.self,
                ContactsCommand.self,
                FilesCommand.self,
                HomeCommand.self,
                LocationCommand.self,
                MailCommand.self,
                MapsCommand.self,
                MessagesCommand.self,
                MusicCommand.self,
                NotesCommand.self,
                PhoneCommand.self,
                PhotosCommand.self,
                RemindersCommand.self,
                ShortcutsCommand.self,
                UtilitiesCommand.self,
                VoiceMemosCommand.self,
                VoicemailCommand.self,
                WeatherCommand.self,
            ]
        )
    }
}

/// `imcp mcp`: the stdio proxy that MCP clients start.
struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run the MCP server on standard input and output.",
        discussion: """
            Examples:
              imcp mcp

            MCP clients start this command, or the same program by the name imcp-server.
            It relays messages between the client and iMCP, and waits for iMCP when it isn't open.
            """
    )

    /// Runs the proxy. The program's entry point sets this,
    /// because the proxy logs through the entry point's logger.
    nonisolated(unsafe) static var runProxy: @Sendable () async throws -> Void = {}

    func run() async throws {
        try await Self.runProxy()
    }
}
