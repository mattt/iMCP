import Foundation
import XCTest

final class ToolCheckTests: XCTestCase {
    private func manifest() throws -> ToolManifestDocument {
        let json = #"""
            {"tools":[
              {"service":"A","name":"a_list","inputSchema":{"type":"object","properties":{"limit":{},"kind":{}},
               "required":["kind"]},"readOnly":true},
              {"service":"A","name":"a_empty","inputSchema":{"type":"object"}}
            ]}
            """#
        return try JSONDecoder().decode(ToolManifestDocument.self, from: Data(json.utf8))
    }

    private func check(_ uses: [ToolUse], pending: [String] = []) throws -> ToolCheck {
        ToolCheck(manifest: try manifest(), commands: [("a list", uses)], toolsWithoutCommands: pending)
    }

    private let list = ToolUse("a_list", ["limit": "limit"], constants: ["kind": "x"])

    func testMatchingCommandsPass() throws {
        let result = try check([list, ToolUse("a_empty")])
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.warnings, [])
    }

    func testMissingCommandFailsUnlessItIsListed() throws {
        XCTAssertEqual(try check([list]).errors, ["The tool a_empty in A has no imcp command."])
        XCTAssertEqual(try check([list], pending: ["a_empty"]).errors, [])
    }

    func testUnknownToolFails() throws {
        let result = try check([list, ToolUse("a_empty"), ToolUse("b_list")])
        XCTAssertEqual(result.errors, [#""imcp a list" calls b_list, which isn't a tool."#])
    }

    func testUnknownPropertyFails() throws {
        let use = ToolUse("a_list", ["max": "maximum"], constants: ["kind": "x", "output": "image"])
        XCTAssertEqual(
            try check([use, ToolUse("a_empty")]).errors,
            [
                #""imcp a list" sends max as maximum, which a_list doesn't have."#,
                #""imcp a list" always sends output, which a_list doesn't have."#,
            ]
        )
    }

    func testRequiredPropertyWithoutAFlagIsAWarning() throws {
        let result = try check([ToolUse("a_list"), ToolUse("a_empty")])
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.warnings, [#""imcp a list" has no flag for kind, which a_list requires."#])
    }

    func testListFailsForAToolWithACommandAndForAnUnknownTool() throws {
        XCTAssertEqual(
            try check([list, ToolUse("a_empty")], pending: ["a_list", "gone"]).errors,
            [
                "toolsWithoutCommands lists a_list, which has a command. Remove its line.",
                "toolsWithoutCommands lists gone, which isn't a tool.",
            ]
        )
    }

    func testListIsInAlphabeticalOrderWithoutDuplicates() {
        XCTAssertEqual(toolsWithoutCommands, Set(toolsWithoutCommands).sorted())
    }

    func testCommandFailsAndIsHidden() async throws {
        var runner = CommandRunner()
        runner.input = Data(#"{"tools":[]}"#.utf8)
        let outcome = await runner.run("__check-tools", "-")
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertTrue(outcome.errors.contains("error: \"imcp utilities beep\" calls utilities_beep"), outcome.errors)
        XCTAssertFalse(Root.helpMessage().contains("__check-tools"))
        runner.input = Data("no".utf8)
        let invalid = await runner.run("__check-tools", "-")
        XCTAssertEqual(invalid.exitCode, 1)
    }
}
