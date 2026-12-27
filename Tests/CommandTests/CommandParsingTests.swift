import ArgumentParser
import Foundation
import MCP
import XCTest

/// Parses a command line and returns the call that it makes. Service tests use this.
func parsedCall(_ arguments: String...) throws -> ToolCall {
    let command = try Root.parseAsRoot(arguments)
    return try XCTUnwrap(command as? any ToolCommand, "\(arguments) isn't a tool command").call()
}

final class CommandParsingTests: XCTestCase {
    func testUtilities() throws {
        XCTAssertEqual(try parsedCall("utilities", "beep"), ToolCall(tool: "utilities_beep"))
        XCTAssertEqual(
            try parsedCall("utilities", "beep", "--sound", "Ping"),
            ToolCall(tool: "utilities_beep", arguments: ["sound": "Ping"])
        )
    }

    func testLocation() throws {
        XCTAssertEqual(try parsedCall("location", "current"), ToolCall(tool: "location_current"))
        XCTAssertEqual(
            try parsedCall("location", "geocode", "1 Infinite Loop"),
            ToolCall(tool: "location_geocode", arguments: ["address": "1 Infinite Loop"])
        )
        XCTAssertEqual(
            try parsedCall("location", "geocode", "--latitude", "-37.3", "--longitude", "-122"),
            ToolCall(
                tool: "location_reverse-geocode",
                arguments: ["latitude": .double(-37.3), "longitude": .double(-122)]
            )
        )
        for arguments in [[], ["--latitude", "1"], ["Here", "--latitude", "1", "--longitude", "2"]] {
            XCTAssertThrowsError(try Root.parseAsRoot(["location", "geocode"] + arguments)) {
                XCTAssertEqual(Root.exitCode(for: $0).rawValue, 64)
            }
        }
    }

    func testWeather() throws {
        let place: [String: Value] = ["latitude": .double(45.5), "longitude": .double(-122.6)]
        let flags = ["--latitude", "45.5", "--longitude", "-122.6"]
        func call(_ arguments: [String]) throws -> ToolCall {
            try XCTUnwrap(try Root.parseAsRoot(["weather"] + arguments) as? any ToolCommand).call()
        }
        XCTAssertEqual(try call(["current"] + flags), ToolCall(tool: "weather_current", arguments: place))
        XCTAssertEqual(
            try call(["daily"] + flags + ["--days", "3"]),
            ToolCall(tool: "weather_daily", arguments: place.merging(["days": 3]) { $1 })
        )
        XCTAssertEqual(
            try call(["hourly"] + flags + ["--hours", "6"]),
            ToolCall(tool: "weather_hourly", arguments: place.merging(["hours": 6]) { $1 })
        )
        XCTAssertEqual(
            try call(["minute"] + flags + ["--minutes", "30"]),
            ToolCall(tool: "weather_minute", arguments: place.merging(["minutes": 30]) { $1 })
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["weather", "current"]))
    }

    func testRepeatedFlagsBecomeAnArrayAndMissingOnesAreLeftOut() {
        let use = ToolUse("t", ["calendar": "calendar_names", "all-day": "isAllDay"], constants: ["output": "image"])
        XCTAssertEqual(
            use.call(["calendar": ["Work", "Home"], "all-day": true]).arguments,
            ["calendar_names": ["Work", "Home"], "isAllDay": true, "output": "image"]
        )
        XCTAssertEqual(use.call(["calendar": [String](), "all-day": nil]).arguments, ["output": "image"])
    }

    // MARK: - Every command

    func testEveryToolCommandLeadsWithExamplesAndEndsWithItsTools() {
        for entry in CommandTable.entries() {
            let name = entry.path.joined(separator: " ")
            let discussion = entry.command.configuration.discussion
            XCTAssertTrue(discussion.hasPrefix("Examples:\n  imcp \(name)"), name)
            let last = discussion.split(separator: "\n").last ?? ""
            XCTAssertTrue(last.hasPrefix("Tool"), name)
            for use in entry.command.uses {
                XCTAssertTrue(last.contains(use.tool), "\(name) doesn't name \(use.tool)")
            }
        }
    }

    func testServiceCommandsAreNamedForTheirServices() {
        XCTAssertFalse(CommandTable.services.isEmpty)
        for service in CommandTable.services {
            XCTAssertEqual(service.id, service.name.lowercased().replacingOccurrences(of: " ", with: "-"))
        }
    }

    func testCompletionScripts() async {
        for shell in ["bash", "zsh", "fish"] {
            let outcome = await CommandRunner().run("completion", shell)
            XCTAssertEqual(outcome.exitCode, 0)
            XCTAssertTrue(outcome.text.contains("imcp"))
        }
        let unknown = await CommandRunner().run("completion", "tcsh")
        XCTAssertEqual(unknown.exitCode, 64)
    }

    // MARK: - Confirmation

    /// Stands in for a command that deletes something.
    private struct Delete: ConfirmedToolCommand {
        static let uses = [ToolUse("things_delete", ["id": "id"])]
        @Argument var id: String
        @OptionGroup var confirmation: ConfirmationOptions
        @OptionGroup var output: OutputOptions
        var question: String { "Delete \(id)?" }
        func call() -> ToolCall { Self.use.call(["id": id]) }
    }

    func testConfirmation() throws {
        var asked = ""
        func confirm(_ arguments: [String], isTerminal: Bool, answer: String?) throws {
            var environment = CommandEnvironment.system
            environment.isInputTerminal = isTerminal
            environment.readLine = { answer }
            environment.writeError = { asked += String(decoding: $0, as: UTF8.self) }
            try Delete.parse(arguments).confirm(environment)
        }
        func code(_ body: () throws -> Void) -> CommandExitCode? {
            do {
                try body()
                return nil
            } catch {
                return (error as? CommandFailure)?.code
            }
        }
        XCTAssertNil(code { try confirm(["a"], isTerminal: true, answer: "y") })
        XCTAssertEqual(asked, "Delete a? [y/N] ")
        XCTAssertEqual(code { try confirm(["a"], isTerminal: true, answer: "") }, .cancelled)
        XCTAssertEqual(code { try confirm(["a"], isTerminal: true, answer: nil) }, .cancelled)
        asked = ""
        XCTAssertEqual(code { try confirm(["a"], isTerminal: false, answer: "y") }, .failure)
        XCTAssertNil(code { try confirm(["a", "--yes"], isTerminal: false, answer: nil) })
        XCTAssertEqual(asked, "", "Without a terminal there is no prompt")
    }
}
