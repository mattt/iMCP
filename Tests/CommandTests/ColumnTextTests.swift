import ArgumentParser
import XCTest

final class ColumnTextTests: XCTestCase {
    private let rows = [
        ["Lunch\nat noon", "", "2026-12-01", "id-1"], ["A\u{1B}[31m", "ann@example.com", "", "id-22"],
    ]

    func testPlainRowsAreWholeSingleLinesWithoutEmptyColumns() {
        XCTAssertEqual(
            ColumnText.format(rows, style: .plain),
            """
            Lunch at noon  2026-12-01  id-1
            A[31m  ann@example.com  id-22
            """
        )
    }

    func testRowsAreAlignedOnATerminal() {
        XCTAssertEqual(
            ColumnText.format(rows, style: TextStyle(usesColor: true, width: 80)),
            """
            \u{1B}[1mLunch at noon\u{1B}[0m                   2026-12-01  id-1
            \u{1B}[1mA[31m\u{1B}[0m          ann@example.com              id-22
            """
        )
    }

    func testLongRowsAreCutToTheTerminalButIdentifiersStayWhole() {
        let id = String(repeating: "9", count: 20)
        let long = String(repeating: "x", count: 50)
        let line = ColumnText.format([[long, "2026-12-01", id]], style: TextStyle(width: 50))
        XCTAssertEqual(line.count, 50)
        XCTAssertTrue(line.hasSuffix("…  2026-12-01  \(id)"), line)
        // A terminal that is too narrow for the identifier still gets all of it.
        XCTAssertTrue(ColumnText.format([[long, id]], style: TextStyle(width: 10)).hasSuffix(id))
    }

    /// Checks that the names in each command's ``ToolUse`` are flags or arguments that its help shows.
    func testToolUsesNameFlagsAndArguments() {
        let services = [
            "mail", "maps", "messages", "music", "phone", "shortcuts", "voice-memos", "voicemail",
        ]
        for service in services {
            let entries = CommandTable.entries().filter { $0.path.first == service }
            XCTAssertFalse(entries.isEmpty, service)
            for entry in entries {
                let help = Root.helpMessage(for: entry.command, columns: 1000)
                for use in entry.command.uses {
                    for name in use.properties.keys {
                        let isNamed =
                            help.contains("<\(name)>")
                            || help.range(of: "[ /]--\(name)[ /\n]", options: .regularExpression) != nil
                        XCTAssertTrue(isNamed, "\(entry.path) has no \(name):\n\(help)")
                    }
                }
            }
        }
    }
}
