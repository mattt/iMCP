import Foundation
import MCP
import XCTest

/// What the tests of the Calendar, Reminders, Contacts, and Notes commands share.
class OrganizerCommandTestCase: XCTestCase {
    /// Parses a command line and returns the call that it makes.
    func toolCall(_ arguments: [String]) throws -> ToolCall {
        let command = try Root.parseAsRoot(arguments)
        return try XCTUnwrap(command as? any ToolCommand, "\(arguments) isn't a tool command").call()
    }

    func toolCall(_ arguments: String...) throws -> ToolCall {
        try toolCall(arguments)
    }

    /// Checks that the parser rejects a command line.
    func assertUsageError(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try toolCall(arguments), "\(arguments)", file: file, line: line) {
            XCTAssertEqual(Root.exitCode(for: $0).rawValue, 64, "\($0)", file: file, line: line)
        }
    }

    func assertUsageError(_ arguments: String..., file: StaticString = #filePath, line: UInt = #line) {
        assertUsageError(arguments, file: file, line: line)
    }
}
