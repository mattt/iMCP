import ArgumentParser

/// `imcp utilities`
struct UtilitiesCommand: ServiceCommand {
    static let serviceName = "Utilities"
    static let configuration = CommandConfiguration(
        commandName: "utilities",
        abstract: "Play a system sound.",
        subcommands: [Beep.self]
    )

    struct Beep: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Play a system sound.",
            discussion: """
                Examples:
                  imcp utilities beep
                  imcp utilities beep --sound Glass

                Tool: utilities_beep
                """
        )
        static let uses = [ToolUse("utilities_beep", ["sound": "sound"])]

        @Option(help: "The sound's name, such as Ping, Glass, or Submarine.")
        var sound: String?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["sound": sound])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            result == .bool(true) ? "" : GenericText.format(result, style: style)
        }

        static func check(_ result: JSONText) throws {
            guard result != .bool(false) else {
                throw CommandFailure(code: .failure, message: "The sound didn't play.")
            }
        }
    }
}
