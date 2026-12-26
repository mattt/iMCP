import Foundation
import MCP
import XCTest

final class MessagesCommandTests: XCTestCase {
    func testCommandsMatchTheTools() throws {
        try assertCommands(of: MessagesCommand.self, match: MessageService.shared.tools)
    }

    // MARK: - Parsing

    func testList() throws {
        XCTAssertEqual(try parsedCall("messages", "list"), ToolCall(tool: "messages_fetch"))
        XCTAssertEqual(
            try parsedCall(
                "messages",
                "list",
                "--participant",
                "+15551234567",
                "--participant",
                "ann@example.com",
                "--chat-id",
                "iMessage;-;+15551234567",
                "--start",
                "2026-12-01",
                "--end",
                "2026-12-02T09:30:00Z",
                "--query",
                "dinner",
                "--unread",
                "--limit",
                "5",
                "--attachments"
            ),
            ToolCall(
                tool: "messages_fetch",
                arguments: [
                    "participants": ["+15551234567", "ann@example.com"],
                    "chatId": "iMessage;-;+15551234567",
                    "start": "2026-12-01", "end": "2026-12-02T09:30:00Z",
                    "query": "dinner", "isRead": false, "limit": 5, "attachments": true,
                ]
            )
        )
    }

    func testChats() throws {
        XCTAssertEqual(try parsedCall("messages", "chats", "list"), ToolCall(tool: "messages_chats"))
        XCTAssertEqual(
            try parsedCall("messages", "chats", "list", "--query", "fam", "--participant", "a@example.com", "-L", "3"),
            ToolCall(
                tool: "messages_chats",
                arguments: ["query": "fam", "participants": ["a@example.com"], "limit": 3]
            )
        )
    }

    func testAttachment() throws {
        XCTAssertEqual(
            try parsedCall("messages", "attachment", "ABC", "--max-bytes", "1000", "-o", "a.heic"),
            ToolCall(tool: "messages_attachment_read", arguments: ["id": "ABC", "maxBytes": 1000])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["messages", "attachment", "ABC", "--json", "-o", "a"]))
    }

    // MARK: - Text

    func testMessageText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@type":"Conversation","hasPart":[
                {"@id":"3","sender":{"@id":"+1555"},"text":"One\nTwo","createdAt":"2026-12-01T12:00:00Z","isRead":false,
                "isPartOf":{"@id":"c1","name":"Family","participant":[{"@id":"+1555"},{"@id":"+1666"}]},
                "attachment":[{"@id":"A1","name":"a.heic","encodingFormat":"image/heic","contentSize":12}]},
                {"@id":"2","sender":{"@id":"me"},"text":"Hi\u001b[2J","createdAt":"2026-12-01T11:00:00Z","isRead":false,
                "isPartOf":{"@id":"c1"}},
                {"@id":"1","sender":{"@id":"+1666"},"text":"Yo","createdAt":"2026-12-01T10:00:00Z","isRead":true,
                "isPartOf":{"@id":"c2","participant":[{"@id":"+1666"}]}}]}
                """#
        )
        XCTAssertEqual(
            MessagesCommand.List.text(for: result, style: .plain),
            """
            +1555  \(LocalTime.text("2026-12-01T12:00:00Z"))  in Family  unread
              One
              Two
              Attachment: a.heic  image/heic  12 bytes  A1

            me  \(LocalTime.text("2026-12-01T11:00:00Z"))  in Family
              Hi[2J

            +1666  \(LocalTime.text("2026-12-01T10:00:00Z"))
              Yo
            """
        )
    }

    func testTruncatedSearchSaysHowFarBackItRead() throws {
        func notes(_ json: String) throws -> [String] {
            MessagesCommand.List.notes(for: try JSONText(parsing: json))
        }
        let date = "2026-11-01T12:00:00Z"
        let note = "The search read back only to \(LocalTime.text(date)). Add --end \(date) to search older messages."
        XCTAssertEqual(try notes(#"{"hasPart":[{"@id":"1"}]}"#), [])
        XCTAssertEqual(
            try notes(#"{"hasPart":[{"@id":"1"}],"truncated":true,"searchedBackTo":"\#(date)"}"#),
            [note]
        )
        XCTAssertEqual(
            try notes(#"{"hasPart":[],"truncated":true,"searchedBackTo":"\#(date)"}"#),
            ["No results.", note]
        )
        XCTAssertEqual(
            try notes(#"{"hasPart":[{"@id":"1"}],"truncated":true}"#),
            ["The search covered only the newest messages."]
        )
    }

    func testChatText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@graph":[
                {"@id":"c1","name":"Family","participant":[{"@id":"+1555"}],"lastMessageDate":"2026-12-01T12:00:00Z"},
                {"@id":"c2","participant":[{"@id":"+1555"},{"@id":"+1666"}]}]}
                """#
        )
        XCTAssertEqual(
            MessagesCommand.Chats.List.text(for: result, style: .plain),
            """
            Family  \(LocalTime.text("2026-12-01T12:00:00Z"))  c1
            +1555, +1666  c2
            """
        )
    }
}

/// Runs the commands against the stub app.
@MainActor
final class MessagesAttachmentOutputTests: XCTestCase {
    func testAttachmentIsDecodedFromTheResult() async throws {
        let bytes = Data((0 ..< 5000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let json =
            #"{"@id":"A","content":"\#(bytes.base64EncodedString())","encoding":"base64","encodingFormat":"image/heic"}"#
        let app = try StubApp { call in
            let isKnown = call.arguments?["id"] == "A"
            return CallTool.Result(
                content: [.text(text: isKnown ? json : "No attachment", annotations: nil, _meta: nil)],
                isError: call.arguments?["id"] == "missing"
            )
        }
        defer { app.stop() }
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: url) }

        let file = await runner.run("messages", "attachment", "A", "-o", url.path)
        XCTAssertEqual(file.exitCode, 0, file.errors)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(file.output.isEmpty)

        let pipe = await runner.run("messages", "attachment", "A")
        XCTAssertEqual(pipe.output, bytes)
        let raw = await runner.run("messages", "attachment", "A", "--json")
        XCTAssertEqual(raw.text, json + "\n")

        let missing = await runner.run("messages", "attachment", "missing")
        XCTAssertEqual(missing.exitCode, 1)
        XCTAssertEqual(missing.errors, "imcp: No attachment\n")
        let unreadable = await runner.run("messages", "attachment", "other")
        XCTAssertEqual(unreadable.exitCode, 1)

        // A terminal gets an error before the app gets a call.
        runner.isOutputTerminal = true
        let count = app.calls.count
        let terminal = await runner.run("messages", "attachment", "A")
        XCTAssertEqual(terminal.exitCode, 1)
        XCTAssertTrue(terminal.output.isEmpty)
        XCTAssertEqual(app.calls.count, count)
    }
}
