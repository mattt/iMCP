import Foundation
import MCP
import XCTest

final class RemindersCommandTests: OrganizerCommandTestCase {
    // MARK: - Reading

    func testList() throws {
        XCTAssertEqual(try toolCall("reminders", "list"), ToolCall(tool: "reminders_fetch"))
        XCTAssertEqual(
            try toolCall(
                ["reminders", "list", "--no-completed", "--start", "2026-12-26", "--end", "2026-12-27T10:00"]
                    + ["--list", "Home", "--list", "Work", "--query", "milk"]
            ),
            ToolCall(
                tool: "reminders_fetch",
                arguments: [
                    "completed": false,
                    "start": "2026-12-26",
                    "end": "2026-12-27T10:00",
                    "lists": ["Home", "Work"],
                    "query": "milk",
                ]
            )
        )
        XCTAssertEqual(try toolCall("reminders", "list", "--today"), ToolCall(tool: "reminders_today"))
        XCTAssertEqual(
            try toolCall("reminders", "list", "--today", "--no-include-overdue"),
            ToolCall(tool: "reminders_today", arguments: ["include_overdue": false])
        )
        XCTAssertEqual(try toolCall("reminders", "list", "--overdue"), ToolCall(tool: "reminders_overdue"))
        XCTAssertEqual(
            try toolCall("reminders", "list", "--upcoming", "3"),
            ToolCall(tool: "reminders_upcoming", arguments: ["days": 3])
        )
        assertUsageError("reminders", "list", "--today", "--overdue")
        assertUsageError("reminders", "list", "--upcoming", "3", "--list", "Home")
        assertUsageError("reminders", "list", "--include-overdue")
    }

    func testSearch() throws {
        XCTAssertEqual(
            try toolCall("reminders", "search", "milk"),
            ToolCall(tool: "reminders_search", arguments: ["query": "milk"])
        )
        XCTAssertEqual(
            try toolCall(
                ["reminders", "search", "milk", "--include-completed", "--list", "Home", "--list-id", "l1"]
                    + ["-L", "5", "--offset", "10"]
            ),
            ToolCall(
                tool: "reminders_search",
                arguments: [
                    "query": "milk",
                    "include_completed": true,
                    "list": "Home",
                    "list_id": "l1",
                    "limit": 5,
                    "offset": 10,
                ]
            )
        )
        assertUsageError("reminders", "search")
        assertUsageError("reminders", "search", "milk", "--limit", "0")
    }

    func testViewAndLocate() throws {
        XCTAssertEqual(
            try toolCall("reminders", "view", "r1"),
            ToolCall(tool: "reminders_get", arguments: ["identifier": "r1"])
        )
        XCTAssertEqual(
            try toolCall("reminders", "locate", "1 Apple Park Way, Cupertino"),
            ToolCall(tool: "reminders_resolve_location", arguments: ["query": "1 Apple Park Way, Cupertino"])
        )
    }

    // MARK: - Changing

    func testCreate() throws {
        XCTAssertEqual(
            try toolCall("reminders", "create", "--title", "Milk"),
            ToolCall(tool: "reminders_create", arguments: ["title": "Milk"])
        )
        XCTAssertEqual(
            try toolCall(
                ["reminders", "create", "--title", "Rent", "--notes", "Transfer", "--url", "https://example.com"]
                    + ["--list", "Home", "--start", "2026-12-30", "--due", "2026-12-31 09:00", "--priority", "high"]
                    + ["--recurrence", "monthly 1,15", "--alarm", "1d", "--alarm", "2026-12-31 08:00"]
            ),
            ToolCall(
                tool: "reminders_create",
                arguments: [
                    "title": "Rent",
                    "notes": "Transfer",
                    "url": "https://example.com",
                    "list": "Home",
                    "start": "2026-12-30",
                    "due": "2026-12-31 09:00",
                    "priority": "high",
                    "recurrence": "monthly 1,15",
                    "alarms": ["1d", "2026-12-31 08:00"],
                ]
            )
        )
        XCTAssertEqual(
            try toolCall("reminders", "create", "--title", "Milk", "--priority", "5").arguments["priority"],
            5
        )
        assertUsageError("reminders", "create")
        assertUsageError("reminders", "create", "--title", "Milk", "--alarm", "1d", "--input", "-")
    }

    func testEdit() throws {
        XCTAssertEqual(
            try toolCall(
                ["reminders", "edit", "r1", "--title", "Oat milk", "--completed", "--completion-date", "2026-12-24"]
            ),
            ToolCall(
                tool: "reminders_update",
                arguments: [
                    "identifier": "r1",
                    "title": "Oat milk",
                    "completed": true,
                    "completion_date": "2026-12-24",
                ]
            )
        )
        XCTAssertEqual(
            try toolCall(
                ["reminders", "edit", "r1", "--notes", "", "--url", "", "--start", "", "--due", ""]
                    + ["--recurrence", "", "--no-alarms", "--no-completed"]
            ).arguments,
            [
                "identifier": "r1",
                "notes": .null,
                "url": .null,
                "start": .null,
                "due": .null,
                "recurrence": .null,
                "alarms": .null,
                "completed": false,
            ]
        )
        XCTAssertEqual(
            try toolCall("reminders", "edit", "r1", "--recurrence", #"{"frequency":"daily","interval":2}"#).arguments,
            ["identifier": "r1", "recurrence": ["frequency": "daily", "interval": 2]]
        )
        assertUsageError("reminders", "edit", "r1")
        assertUsageError("reminders", "edit", "r1", "--completion-date", "2026-12-24")
        assertUsageError("reminders", "edit", "r1", "--no-alarms", "--alarm", "1d")
    }

    func testTextCanStartWithAHyphen() throws {
        XCTAssertEqual(
            try toolCall("reminders", "create", "--title", "- Trip", "--notes", "- passport").arguments,
            ["title": "- Trip", "notes": "- passport"]
        )
        XCTAssertEqual(
            try toolCall("reminders", "lists", "rename", "--name", "- Old", "--title", "- New").arguments,
            ["name": "- Old", "title": "- New"]
        )
    }

    func testAlarmsFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"[{"type":"proximity","address":"1 Main St, Portland"}]"#.utf8).write(to: file)
        let alarms: Value = [["type": "proximity", "address": "1 Main St, Portland"]]
        XCTAssertEqual(
            try toolCall("reminders", "create", "--title", "Milk", "--input", file.path).arguments,
            ["title": "Milk", "alarms": alarms]
        )
        XCTAssertEqual(
            try toolCall("reminders", "edit", "r1", "--input", file.path).arguments,
            ["identifier": "r1", "alarms": alarms]
        )
    }

    func testCompleteAndDelete() throws {
        XCTAssertEqual(
            try toolCall("reminders", "complete", "r1", "r2", "--completion-date", "2026-12-24"),
            ToolCall(
                tool: "reminders_complete",
                arguments: ["identifiers": ["r1", "r2"], "completion_date": "2026-12-24"]
            )
        )
        XCTAssertEqual(
            try toolCall("reminders", "complete", "r1", "--no-completed").arguments,
            ["identifiers": ["r1"], "completed": false]
        )
        XCTAssertEqual(
            try toolCall("reminders", "delete", "r1"),
            ToolCall(tool: "reminders_delete", arguments: ["identifier": "r1"])
        )
        XCTAssertEqual(
            try toolCall("reminders", "delete", "r1", "r2"),
            ToolCall(tool: "reminders_delete_batch", arguments: ["identifiers": ["r1", "r2"]])
        )
        XCTAssertEqual(
            try toolCall("reminders", "delete", "r1", "r1"),
            ToolCall(tool: "reminders_delete", arguments: ["identifier": "r1"])
        )
        XCTAssertEqual(try RemindersCommand.Delete.parse(["r1", "r2", "r1"]).question, "Delete 2 reminders?")
        XCTAssertEqual(try RemindersCommand.Delete.parse(["r1"]).question, #"Delete the reminder "r1"?"#)
        XCTAssertEqual(try RemindersCommand.Delete.parse(["r1", "r2"]).question, "Delete 2 reminders?")
        assertUsageError("reminders", "complete")
        assertUsageError("reminders", "delete")
        assertUsageError(["reminders", "delete"] + (0 ... 50).map { "r\($0)" })
        assertUsageError("reminders", "complete", "r1", "--no-completed", "--completion-date", "2026-12-24")
    }

    func testLists() throws {
        XCTAssertEqual(try toolCall("reminders", "lists", "list"), ToolCall(tool: "reminders_lists"))
        XCTAssertEqual(
            try toolCall("reminders", "lists", "view", "l1"),
            ToolCall(tool: "reminders_lists_get", arguments: ["identifier": "l1"])
        )
        XCTAssertEqual(
            try toolCall("reminders", "lists", "create", "--title", "Food", "--color", "#00FF00"),
            ToolCall(tool: "reminders_lists_create", arguments: ["title": "Food", "color": "#00FF00"])
        )
        XCTAssertEqual(
            try toolCall("reminders", "lists", "edit", "l1", "--title", "Food", "--color", "green"),
            ToolCall(
                tool: "reminders_lists_update",
                arguments: ["identifier": "l1", "title": "Food", "color": "green"]
            )
        )
        XCTAssertEqual(
            try toolCall("reminders", "lists", "rename", "--name", "Groceries", "--title", "Food"),
            ToolCall(tool: "reminders_lists_rename", arguments: ["name": "Groceries", "title": "Food"])
        )
        XCTAssertEqual(
            try toolCall("reminders", "lists", "delete", "--name", "Groceries"),
            ToolCall(tool: "reminders_lists_delete", arguments: ["name": "Groceries"])
        )
        XCTAssertEqual(
            try RemindersCommand.Lists.Delete.parse(["--name", "Groceries"]).question,
            #"Delete the list "Groceries" and every reminder in it?"#
        )
        assertUsageError("reminders", "lists", "view")
        assertUsageError("reminders", "lists", "delete", "l1", "--name", "Groceries")
        assertUsageError("reminders", "lists", "edit", "l1")
        assertUsageError("reminders", "lists", "rename", "l1")
    }

    // MARK: - Text

    func testListTextOfBothForms() throws {
        let fetched = try JSONText(
            parsing: #"""
                {"@graph":[{"@id":"r1","actionStatus":"PotentialAction","name":"Milk","object":{"name":"Home"},
                "priority":1,"scheduledTime":"2026-12-26T00:00:00"},
                {"@id":"r2","actionStatus":"CompletedAction","name":"Rent","scheduledTime":"2026-12-26T09:30:00"}]}
                """#
        )
        XCTAssertEqual(
            RemindersCommand.List.text(for: fetched, style: .plain),
            "Milk  2026-12-26  Home  high priority  r1\nRent  2026-12-26 09:30  completed  r2"
        )
        let viewed = try JSONText(
            parsing: #"""
                {"count":1,"items":[{"allDay":true,"completed":false,"dueDate":"2026-12-26","identifier":"r1",
                "list":"Home","priority":"none","priorityValue":0,"title":"Milk"}]}
                """#
        )
        XCTAssertEqual(RemindersCommand.List.text(for: viewed, style: .plain), "Milk  2026-12-26  Home  r1")
    }

    func testReminderText() throws {
        let reminder = try JSONText(
            parsing: #"""
                {"alarms":[{"label":"1d","minutes":1440,"type":"relative"}],"allDay":false,"completed":false,
                "dueDate":"2026-12-26T09:30:00","identifier":"r1","list":"Home","notes":"Two\nlines",
                "priority":"high","priorityValue":1,"title":"Milk"}
                """#
        )
        XCTAssertEqual(
            RemindersCommand.View.text(for: reminder, style: .plain),
            """
            title: Milk
            due: 2026-12-26 09:30
            list: Home
            priority: high
            completed: no
            id: r1
            notes:
              Two
              lines
            alarms:
              label: 1d  minutes: 1440  type: relative
            """
        )
    }

    func testListOfListsText() throws {
        let result = try JSONText(
            parsing: #"[{"color":"green","identifier":"l1","isEditable":false,"source":"iCloud","title":"Food"}]"#
        )
        XCTAssertEqual(
            RemindersCommand.Lists.List.text(for: result, style: .plain),
            "Food  iCloud  green  read-only  l1"
        )
    }
}

/// Runs the Reminders commands whose output or exit code isn't the usual one.
@MainActor
final class RemindersOneShotTests: XCTestCase {
    private var app: StubApp!

    override func tearDown() async throws {
        app?.stop()
        app = nil
    }

    private func runner(returning text: String) throws -> CommandRunner {
        app = try StubApp(tools: []) { _ in
            CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        return CommandRunner(app: app, credential: try app.trustedCredential())
    }

    func testABatchWithAFailureIsAFailure() async throws {
        let result = #"""
            {"failed":["r2"],"operation":"complete","results":[{"identifier":"r1","status":"succeeded","title":"Milk"},
            {"code":"reminder_not_found","identifier":"r2","message":"No reminder found.","status":"failed"}],
            "status":"partial","succeeded":["r1"]}
            """#
        let runner = try runner(returning: result)
        let outcome = await runner.run("reminders", "complete", "r1", "r2")
        XCTAssertEqual(outcome.exitCode, 1)
        XCTAssertEqual(outcome.text, "Milk  completed  r1\nfailed  No reminder found.  r2\n")
        XCTAssertEqual(outcome.errors, "imcp: 1 of 2 reminders failed, were skipped, or may not have changed.\n")

        let json = await runner.run("reminders", "complete", "r1", "r2", "--json")
        XCTAssertEqual(json.exitCode, 1)
        XCTAssertEqual(json.text, result + "\n")
    }

    func testABatchWithoutAFailureSucceeds() async throws {
        let runner = try runner(
            returning:
                #"{"operation":"complete","results":[{"identifier":"r1","status":"unchanged"}],"status":"completed"}"#
        )
        let outcome = await runner.run("reminders", "complete", "r1")
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(outcome.text, "unchanged  r1\n")
    }

    func testDeleteAsksBeforeItCallsTheTool() async throws {
        var runner = try runner(returning: #"{"deleted":true,"identifier":"r1"}"#)
        let refused = await runner.run("reminders", "delete", "r1")
        XCTAssertEqual(refused.exitCode, 1)
        XCTAssertTrue(refused.errors.contains("--yes"), refused.errors)

        runner.isInputTerminal = true
        runner.answer = "n"
        let declined = await runner.run("reminders", "delete", "r1", "r2")
        XCTAssertEqual(declined.exitCode, 2)
        XCTAssertTrue(app.calls.isEmpty)

        let deleted = await runner.run("reminders", "delete", "r1", "--yes")
        XCTAssertEqual(deleted.exitCode, 0, deleted.errors)
        XCTAssertEqual(deleted.text, "Deleted r1\n")
    }

    func testListsSayWhenTheyAreEmptyOrHaveMore() async throws {
        let empty = await (try runner(returning: #"{"count":0,"items":[]}"#)).run("reminders", "list", "--today")
        XCTAssertEqual(empty.exitCode, 0, empty.errors)
        XCTAssertEqual(empty.text, "")
        XCTAssertEqual(empty.errors, "No results.\n")
        app.stop()

        let page = await
            (try runner(
                returning: #"{"hasMore":true,"items":[{"identifier":"r1","title":"Milk"}],"nextOffset":1,"total":9}"#
            )).run("reminders", "search", "milk")
        XCTAssertEqual(page.text, "Milk  r1\n")
        XCTAssertEqual(page.errors, "9 reminders match. Use --offset 1 to see the next ones.\n")
    }
}
