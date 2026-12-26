import Foundation
import MCP
import XCTest

final class ShortcutsCommandTests: XCTestCase {
    func testList() throws {
        XCTAssertEqual(try parsedCall("shortcuts", "list"), ToolCall(tool: "shortcuts_list"))
        XCTAssertEqual(
            ShortcutsCommand.List.text(for: .array([.string("Resize"), .string("Translate")]), style: .plain),
            "Resize\nTranslate"
        )
        // The name is the identifier, so a terminal shows all of it.
        let long = "Convert Selected Photos to JPEG and Email Them to Me"
        XCTAssertEqual(ShortcutsCommand.List.text(for: .array([.string(long)]), style: TextStyle(width: 40)), long)
    }

    func testRun() throws {
        XCTAssertEqual(
            try parsedCall("shortcuts", "run", "Resize Images"),
            ToolCall(tool: "shortcuts_run", arguments: ["name": "Resize Images"])
        )
        XCTAssertEqual(
            try parsedCall("shortcuts", "run", "Translate", "--text", "Good morning").arguments,
            ["name": "Translate", "input": "Good morning"]
        )
        XCTAssertEqual(
            try parsedCall("shortcuts", "run", "Convert", "--text", "-5 degrees").arguments,
            ["name": "Convert", "input": "-5 degrees"]
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["shortcuts", "run", "Translate", "--text", "a", "--input", "b"]))
        let help = Root.helpMessage(for: ShortcutsCommand.Run.self)
        XCTAssertTrue(help.contains("change or delete things"))
        XCTAssertTrue(help.contains("shows a window"))
    }

    func testRunReadsItsInputFromAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("One\nTwo\n".utf8).write(to: url)
        XCTAssertEqual(
            try parsedCall("shortcuts", "run", "Translate", "--input", url.path).arguments,
            ["name": "Translate", "input": "One\nTwo\n"]
        )
    }

    func testRunPrintsOnlyTheOutput() throws {
        let output = try JSONText(parsing: #"{"success":true,"shortcut":"Translate","output":"Bonjour\nSalut"}"#)
        XCTAssertEqual(ShortcutsCommand.Run.text(for: output, style: .plain), "Bonjour\nSalut")
        let nothing = try JSONText(parsing: #"{"success":true,"shortcut":"Translate"}"#)
        XCTAssertEqual(ShortcutsCommand.Run.text(for: nothing, style: .plain), "")
    }
}
