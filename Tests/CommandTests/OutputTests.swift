import Foundation
import XCTest

final class OutputTests: XCTestCase {
    // MARK: - JSON

    func testJSONKeepsOrderAndNumbers() throws {
        let source = #"{"z":1.10,"a":[true,null,-0.5e3,"q\"\u00e9\ud83d\ude00\n"],"e":{},"l":[]}"#
        let value = try JSONText(parsing: source)
        XCTAssertEqual(value["z"], .number("1.10"))
        XCTAssertEqual(value["a"]?.elements?.last, .string("q\"é😀\n"))
        XCTAssertEqual(
            value.prettyPrinted(),
            """
            {
              "z": 1.10,
              "a": [
                true,
                null,
                -0.5e3,
                "q\\"é😀\\n"
              ],
              "e": {},
              "l": []
            }
            """
        )
        XCTAssertEqual(try JSONText(parsing: value.prettyPrinted()), value)
    }

    func testJSONRejectsMalformedText() {
        for source in [
            "", "{", "[1,]", "{\"a\"}", "01", "1.", "tru", "\"a", "\"\\", "[1] 2", "nul", "\"\\x\"", "-",
            String(repeating: "[", count: 100_000),
        ] {
            XCTAssertThrowsError(try JSONText(parsing: source), source)
        }
    }

    // MARK: - Text

    func testObjectText() throws {
        let value = try JSONText(
            parsing: #"""
                {"@context":"https://schema.org","@type":"Place","name":"Home","geo":{"@type":"G","latitude":1.0},
                "tags":["a","b"],"empty":[],"none":null,"notes":"one\ntwo","people":[{"name":"Ann","age":3}]}
                """#
        )
        XCTAssertEqual(
            GenericText.format(value),
            """
            name: Home
            geo:
              latitude: 1.0
            tags: a, b
            notes:
              one
              two
            people:
              Ann  age: 3
            """
        )
    }

    func testListTextPutsTheNameFirst() throws {
        let value = try JSONText(
            parsing: #"""
                {"@context":"https://schema.org","@graph":[{"identifier":"1","name":"Work","color":"red"},
                {"identifier":"2","title":"Two\nlines","place":{"name":"Office"}}]}
                """#
        )
        XCTAssertEqual(
            GenericText.format(value),
            "Work  identifier: 1  color: red\nTwo lines  identifier: 2  place: Office"
        )
    }

    func testListTextEndsWithTheDocumentsOtherMembers() throws {
        let value = try JSONText(
            parsing: #"{"@context":"x","@graph":[{"name":"A"}],"@type":"T","attribution":"Weather","truncated":true}"#
        )
        XCTAssertEqual(GenericText.format(value), "A\n\nattribution: Weather\ntruncated: true")
        XCTAssertEqual(GenericText.format(try JSONText(parsing: #"{"@graph":[],"truncated":true}"#)), "truncated: true")
    }

    func testTerminalTextIsAlignedAndCut() throws {
        let value = try JSONText(parsing: #"[{"name":"A","id":"0123456789"},{"name":"Long","id":"2"}]"#)
        XCTAssertEqual(
            GenericText.format(value, style: TextStyle(width: 14)),
            "A     id: 012…\nLong  id: 2"
        )
        XCTAssertEqual(
            GenericText.format(try JSONText(parsing: #"[{"name":"A"}]"#), style: TextStyle(usesColor: true, width: 9)),
            "\u{1B}[1mA\u{1B}[0m"
        )
    }

    func testControlSequencesInResultsAreRemoved() throws {
        let value = try JSONText(parsing: #"{"name":"a\u001b[31mb\u0007\u009b\u202ec","l":[{"k\u001b":"\u001b]0;x"}]}"#)
        let text = GenericText.format(value)
        XCTAssertFalse(text.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" || $0.value == 0x9B })
        XCTAssertTrue(text.hasPrefix("name: a[31mbc"))
    }

    func testColorNeedsATerminalAndNoNO_COLOR() {
        var environment = CommandEnvironment.system
        environment.isOutputTerminal = true
        environment.terminalWidth = 80
        environment.variables = ["TERM": "xterm-256color"]
        XCTAssertEqual(environment.textStyle, TextStyle(usesColor: true, width: 80))
        environment.variables["NO_COLOR"] = ""
        XCTAssertTrue(environment.textStyle.usesColor)
        environment.variables["NO_COLOR"] = "1"
        XCTAssertEqual(environment.textStyle, TextStyle(usesColor: false, width: 80))
        environment.variables = ["TERM": "dumb"]
        XCTAssertEqual(environment.textStyle, .plain)
        environment.variables = ["TERM": "xterm-256color"]
        environment.isOutputTerminal = false
        XCTAssertEqual(environment.textStyle, .plain)
    }
}
