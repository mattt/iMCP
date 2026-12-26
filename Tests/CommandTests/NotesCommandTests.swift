import Foundation
import MCP
import XCTest

final class NotesCommandTests: OrganizerCommandTestCase {
    // MARK: - Parsing

    func testList() throws {
        XCTAssertEqual(try toolCall("notes", "list"), ToolCall(tool: "notes_fetch"))
        XCTAssertEqual(
            try toolCall(
                ["notes", "list", "--query", "recipe", "--folder", "Kitchen", "--start", "2026-12-01"]
                    + ["--end", "2026-12-26T10:00", "--tag", "work", "--tag", "#urgent", "--has", "checklist"]
                    + ["--has", "scan", "--pinned", "--no-locked", "--min-words", "10", "--max-words", "100"]
                    + ["--created-start", "2026-01-01", "--created-end", "2026-02-01"]
                    + ["--include-recently-deleted", "-L", "5", "--cursor", "c1"]
            ),
            ToolCall(
                tool: "notes_fetch",
                arguments: [
                    "query": "recipe",
                    "folder": "Kitchen",
                    "start": "2026-12-01",
                    "end": "2026-12-26T10:00",
                    "tag": ["work", "#urgent"],
                    "has": ["checklist", "scan"],
                    "pinned": true,
                    "locked": false,
                    "minWords": 10,
                    "maxWords": 100,
                    "createdStart": "2026-01-01",
                    "createdEnd": "2026-02-01",
                    "includeRecentlyDeleted": true,
                    "limit": 5,
                    "cursor": "c1",
                ]
            )
        )
        assertUsageError("notes", "list", "--has", "music")
        assertUsageError("notes", "list", "--limit", "0")
    }

    func testReading() throws {
        XCTAssertEqual(
            try toolCall("notes", "view", "n1"),
            ToolCall(tool: "notes_read", arguments: ["id": "n1"])
        )
        XCTAssertEqual(
            try toolCall("notes", "view", "n1", "--format", "plain").arguments,
            ["id": "n1", "format": "plain"]
        )
        XCTAssertEqual(
            try toolCall("notes", "attachments", "n1"),
            ToolCall(tool: "notes_attachments", arguments: ["id": "n1"])
        )
        XCTAssertEqual(try toolCall("notes", "folders", "list"), ToolCall(tool: "notes_folders"))
        XCTAssertEqual(try toolCall("notes", "smart-folders", "list"), ToolCall(tool: "notes_smart_folders"))
        XCTAssertEqual(try toolCall("notes", "tags", "list"), ToolCall(tool: "notes_tags"))
        XCTAssertEqual(
            try toolCall("notes", "tags", "list", "--include-recently-deleted"),
            ToolCall(tool: "notes_tags", arguments: ["includeRecentlyDeleted": true])
        )
        XCTAssertEqual(try toolCall("notes", "accounts", "list"), ToolCall(tool: "notes_accounts"))
        XCTAssertEqual(try toolCall("notes", "stats"), ToolCall(tool: "notes_stats"))
        assertUsageError("notes", "view")
    }

    func testCreate() throws {
        XCTAssertEqual(
            try toolCall("notes", "create", "--title", "Plan"),
            ToolCall(tool: "notes_create", arguments: ["title": "Plan"])
        )
        XCTAssertEqual(
            try toolCall(
                ["notes", "create", "--title", "Plan", "--body", "# One", "--format", "markdown"]
                    + ["--folder", "Work/Projects", "--account", "iCloud", "--create-missing-folders"]
            ),
            ToolCall(
                tool: "notes_create",
                arguments: [
                    "title": "Plan",
                    "body": "# One",
                    "format": "markdown",
                    "folder": "Work/Projects",
                    "account": "iCloud",
                    "createMissingFolders": true,
                ]
            )
        )
        XCTAssertEqual(
            try toolCall("notes", "folders", "create", "--name", "Projects", "--parent", "Work", "--account", "iCloud"),
            ToolCall(
                tool: "notes_create_folder",
                arguments: ["name": "Projects", "parent": "Work", "account": "iCloud"]
            )
        )
        assertUsageError("notes", "create", "--body", "Text")
        assertUsageError("notes", "create", "--title", "Plan", "--body", "Text", "--input", "-")
        assertUsageError("notes", "folders", "create")
    }

    func testTextCanStartWithAHyphen() throws {
        XCTAssertEqual(
            try toolCall("notes", "create", "--title", "- List", "--body", "- Milk", "--format", "markdown").arguments,
            ["title": "- List", "body": "- Milk", "format": "markdown"]
        )
        XCTAssertEqual(
            try toolCall("notes", "create", "--title", "Rule", "--body", "--two").arguments["body"],
            "--two"
        )
        XCTAssertEqual(try toolCall("notes", "create", "--title", "Rule", "--body=---").arguments["body"], "---")
        assertUsageError("notes", "create", "--title", "Rule", "--body", "---")
    }

    func testBodyFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("One\nTwo".utf8).write(to: file)
        XCTAssertEqual(
            try toolCall("notes", "create", "--title", "Plan", "--input", file.path).arguments,
            ["title": "Plan", "body": "One\nTwo"]
        )
    }

    // MARK: - Text

    func testListText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@type":"ItemList","itemListElement":[{"@id":"n1","dateModified":"2026-12-26T10:00:00",
                "isPartOf":{"@id":"f1","name":"Work"},"isPinned":true,"name":"Plan","wordCount":3},
                {"@id":"n2","isLocked":true,"name":"Secret"}],"name":"Notes","numberOfItems":2}
                """#
        )
        XCTAssertEqual(
            NotesCommand.List.text(for: result, style: .plain),
            "Plan  2026-12-26 10:00  Work  pinned  n1\nSecret  locked  n2"
        )
    }

    func testNoteText() throws {
        let note = try JSONText(
            parsing: #"""
                {"@context":"https://schema.org","@id":"n1","@type":"NoteDigitalDocument","abstract":"One",
                "dateModified":"2026-12-26T10:00:00","encodingFormat":"text/markdown",
                "isPartOf":{"@id":"f1","account":"iCloud","name":"Work"},"keywords":["a","b"],"name":"Plan",
                "text":"# Plan\n\nOne\u001b[31m","wordCount":2}
                """#
        )
        XCTAssertEqual(
            NotesCommand.View.text(for: note, style: .plain),
            """
            title: Plan
            folder: Work
            account: iCloud
            modified: 2026-12-26 10:00
            id: n1
            keywords: a, b
            wordCount: 2
            --
            # Plan

            One[31m
            """
        )
    }

    func testOtherListText() throws {
        func text(_ command: any ToolCommand.Type, _ element: String) throws -> String {
            command.text(for: try JSONText(parsing: #"{"itemListElement":[\#(element)]}"#), style: .plain)
        }
        XCTAssertEqual(
            try text(
                NotesCommand.Folders.List.self,
                #"{"@id":"f1","account":"iCloud","name":"Projects","numberOfItems":1,"path":"Work/Projects"}"#
            ),
            "Work/Projects  1 note  iCloud  f1"
        )
        XCTAssertEqual(try text(NotesCommand.Tags.List.self, #"{"name":"work","numberOfItems":2}"#), "work  2 notes")
        XCTAssertEqual(
            try text(
                NotesCommand.Accounts.List.self,
                #"{"@id":"a1","name":"iCloud","numberOfFolders":1,"numberOfItems":9,"numberOfRecentlyDeletedItems":2}"#
            ),
            "iCloud  1 folder  9 notes  2 recently deleted  a1"
        )
        XCTAssertEqual(
            try text(NotesCommand.SmartFolders.List.self, #"{"@id":"s1","name":"Tagged","query":"{}"}"#),
            "Tagged  {}  s1"
        )
        XCTAssertEqual(
            try text(NotesCommand.Attachments.self, #"{"@id":"x1","contentSize":10,"kind":"image","name":"a.png"}"#),
            "a.png  image  10 bytes  x1"
        )
        XCTAssertEqual(try text(NotesCommand.Attachments.self, #"{"@id":"x2","kind":"table"}"#), "table  x2")
    }

    func testCreatedText() throws {
        let result = try JSONText(
            parsing: #"{"account":"iCloud","folder":"Notes","identifier":"n1","name":"Plan","scriptIdentifier":"x"}"#
        )
        XCTAssertEqual(
            NotesCommand.Create.text(for: result, style: .plain),
            "name: Plan\nfolder: Notes\naccount: iCloud\nid: n1"
        )
    }
}

/// Runs the Notes command that prints messages next to its list.
@MainActor
final class NotesOneShotTests: XCTestCase {
    func testListSaysHowToContinue() async throws {
        let app = try StubApp { _ in
            let text = #"""
                {"description":"The search stopped early.","itemListElement":[{"@id":"n1","name":"Plan"}],
                "nextCursor":"c1","unreadableNoteIDs":["n2","n3"]}
                """#
            return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let outcome = await runner.run("notes", "list")
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(outcome.text, "Plan  n1\n")
        XCTAssertEqual(
            outcome.errors,
            "The search stopped early.\nunreadableNoteIDs: n2, n3\nMore notes can match. Use --cursor c1 to see the next ones.\n"
        )
    }
}
