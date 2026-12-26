import Foundation
import MCP
import XCTest

final class MailCommandTests: XCTestCase {
    // MARK: - Parsing

    func testMailboxesAndView() throws {
        XCTAssertEqual(try parsedCall("mail", "mailboxes", "list"), ToolCall(tool: "mail_mailboxes_list"))
        XCTAssertEqual(
            try parsedCall("mail", "view", "V10:12:34"),
            ToolCall(tool: "mail_messages_read", arguments: ["id": "V10:12:34"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["mail", "view"]))
    }

    func testSearch() throws {
        XCTAssertEqual(try parsedCall("mail", "search"), ToolCall(tool: "mail_messages_search"))
        XCTAssertEqual(
            try parsedCall(
                "mail",
                "search",
                "--sender",
                "ann",
                "--subject",
                "Lunch",
                "--mailbox",
                "V10:12",
                "--start",
                "2026-12-01",
                "--end",
                "2026-12-02T09:30:00",
                "--unread",
                "-L",
                "5",
                "--cursor",
                "c1"
            ),
            ToolCall(
                tool: "mail_messages_search",
                arguments: [
                    "sender": "ann", "subject": "Lunch", "mailbox": "V10:12",
                    "start": "2026-12-01", "end": "2026-12-02T09:30:00",
                    "isRead": false, "limit": 5, "cursor": "c1",
                ]
            )
        )
        XCTAssertEqual(try parsedCall("mail", "search", "--read").arguments, ["isRead": true])
        XCTAssertThrowsError(try Root.parseAsRoot(["mail", "search", "--read", "--unread"]))
    }

    func testCompose() throws {
        XCTAssertEqual(try parsedCall("mail", "compose"), ToolCall(tool: "mail_compose"))
        XCTAssertEqual(
            try parsedCall(
                "mail",
                "compose",
                "--to",
                "a@example.com",
                "--to",
                "b@example.com",
                "--cc",
                "c@example.com",
                "--bcc",
                "d@example.com",
                "--subject",
                "Hi",
                "--body",
                "Hello"
            ),
            ToolCall(
                tool: "mail_compose",
                arguments: [
                    "to": "a@example.com,b@example.com", "cc": "c@example.com", "bcc": "d@example.com",
                    "subject": "Hi", "body": "Hello",
                ]
            )
        )
        XCTAssertEqual(try parsedCall("mail", "compose", "--body", "- milk").arguments, ["body": "- milk"])
        XCTAssertThrowsError(try Root.parseAsRoot(["mail", "compose", "--body", "a", "--input", "b"]))
    }

    func testComposeReadsTheMessageFromAFileAndSaysThatItOpensAWindow() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("One\nTwo\n".utf8).write(to: url)
        XCTAssertEqual(
            try parsedCall("mail", "compose", "--input", url.path).arguments,
            ["body": "One\nTwo\n"]
        )
        XCTAssertTrue(Root.helpMessage(for: MailCommand.Compose.self).contains("opens a window"))
    }

    // MARK: - Text

    func testMailboxText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@type":"ItemList","itemListElement":[
                {"@id":"V10:1","name":"INBOX","url":"imap://x","account":{"@id":"A","email":"me@example.com"}},
                {"@id":"V10:2","name":null,"url":"local://y","account":null},
                {"@id":"V10:3","name":"INBOX","url":"ews://z","account":{"@id":"B","email":null}}]}
                """#
        )
        XCTAssertEqual(
            MailCommand.Mailboxes.List.text(for: result, style: .plain),
            """
            INBOX  me@example.com  V10:1
            local://y  V10:2
            INBOX  B  V10:3
            """
        )
    }

    func testSearchText() throws {
        let result = try JSONText(
            parsing: #"""
                {"itemListElement":[
                {"@id":"V10:1:2","subject":"Lunch","sender":{"email":"ann@example.com"},
                "dateReceived":"2026-12-01T12:00:00Z","isRead":false},
                {"@id":"V10:1:1","subject":null,"sender":{"email":null},
                "dateReceived":"2026-11-30T12:00:00Z","isRead":true},
                {"@id":"V10:1:0","subject":"","sender":{"email":"bo@example.com"}}],
                "nextCursor":null}
                """#
        )
        XCTAssertEqual(
            MailCommand.Search.text(for: result, style: .plain),
            """
            Lunch  ann@example.com  \(LocalTime.text("2026-12-01T12:00:00Z"))  unread  V10:1:2
            (no subject)  \(LocalTime.text("2026-11-30T12:00:00Z"))  V10:1:1
            (no subject)  bo@example.com  V10:1:0
            """
        )
        let unindexed = try JSONText(
            parsing: #"""
                {"itemListElement":[],"nextCursor":null,
                "localIndex":{"indexedMessageCount":0,"description":"Nothing is indexed."}}
                """#
        )
        XCTAssertEqual(MailCommand.Search.notes(for: unindexed), ["Nothing is indexed."])
    }

    func testMessageText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@id":"V10:1:2","text":"Hi,\n\nNoon?\u001b[2J","encodingFormat":"text/plain",
                "headers":[{"name":"Subject","value":"Lunch\n plans"},{"name":"X-Spam","value":"no"},
                {"name":"From","value":"Ann <ann@example.com>"}],
                "attachment":[{"name":"menu.pdf","encodingFormat":"application/pdf","isStoredSeparately":false}]}
                """#
        )
        XCTAssertEqual(
            MailCommand.View.text(for: result, style: .plain),
            """
            From: Ann <ann@example.com>
            Subject: Lunch plans
            Attachment: menu.pdf (application/pdf)

            Hi,

            Noon?[2J
            """
        )
    }
}

/// Runs the commands against the stub app.
@MainActor
final class MailCommandOutputTests: XCTestCase {
    func testMessagesAboutAListGoToStandardError() async throws {
        let answers = ["empty": #"{"itemListElement":[],"nextCursor":null}"#]
        let app = try StubApp { call in
            let page = #"{"itemListElement":[{"@id":"V1:1:1","subject":"A"}],"nextCursor":"c2"}"#
            let text = call.arguments?["subject"]?.stringValue.flatMap { answers[$0] } ?? page
            return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())

        let page = await runner.run("mail", "search")
        XCTAssertEqual(page.exitCode, 0, page.errors)
        XCTAssertEqual(page.text, "A  V1:1:1\n")
        XCTAssertEqual(page.errors, "There are more results. Add --cursor c2 to see them.\n")

        let empty = await runner.run("mail", "search", "--subject", "empty")
        XCTAssertEqual(empty.exitCode, 0)
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.errors, "No results.\n")

        let json = await runner.run("mail", "search", "--subject", "empty", "--json")
        XCTAssertEqual(json.text, #"{"itemListElement":[],"nextCursor":null}"# + "\n")
        XCTAssertEqual(json.errors, "")
    }

    /// Checks the lists that `printResult` knows and the ones that only the command knows.
    func testEmptyListsSaySoOnce() async throws {
        let app = try StubApp { call in
            let text =
                switch call.name {
                case "messages_chats": #"{"@graph":[]}"#
                case "messages_fetch": #"{"hasPart":[]}"#
                case "music_folders_list": #"{"folders":[],"topLevelPlaylists":[]}"#
                case "music_library_tracks": #"{"tracks":[],"nextOffset":null}"#
                case "music_catalog_search", "maps_search", "shortcuts_list": "[]"
                default: #"{"itemListElement":[]}"#
                }
            return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let outcomes = [
            await runner.run("messages", "chats", "list"), await runner.run("messages", "list"),
            await runner.run("music", "folders", "list"), await runner.run("music", "library", "list"),
            await runner.run("music", "search", "x"), await runner.run("maps", "search", "x"),
            await runner.run("shortcuts", "list"), await runner.run("mail", "mailboxes", "list"),
            await runner.run("phone", "calls", "list"), await runner.run("voicemail", "list"),
            await runner.run("voice-memos", "list"),
        ]
        for (index, outcome) in outcomes.enumerated() {
            XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
            XCTAssertEqual(outcome.text, "", "\(index)")
            XCTAssertEqual(outcome.errors, "No results.\n", "\(index)")
        }
    }

    func testInputThatCannotBeReadIsAFailureWithAMessage() async {
        let path = "/tmp/\(UUID().uuidString)"
        let runner = CommandRunner()
        for outcome in [
            await runner.run("mail", "compose", "--input", path),
            await runner.run("shortcuts", "run", "x", "--input", path),
            await runner.run("music", "library", "add", "--input", path),
        ] {
            XCTAssertEqual(outcome.exitCode, 1)
            XCTAssertTrue(outcome.errors.hasPrefix("imcp: Couldn't read \(path): "), outcome.errors)
        }
    }
}
