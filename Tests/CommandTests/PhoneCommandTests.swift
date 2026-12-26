import MCP
import XCTest

final class PhoneCommandTests: XCTestCase {
    func testCallsList() throws {
        XCTAssertEqual(try parsedCall("phone", "calls", "list"), ToolCall(tool: "phone_calls_fetch"))
        XCTAssertEqual(
            try parsedCall(
                "phone",
                "calls",
                "list",
                "--participant",
                "Ann",
                "--start",
                "2026-12-01",
                "--end",
                "2026-12-02T09:30:00",
                "--call-type",
                "missed",
                "-L",
                "5"
            ),
            ToolCall(
                tool: "phone_calls_fetch",
                arguments: [
                    "participant": "Ann", "start": "2026-12-01", "end": "2026-12-02T09:30:00",
                    "call_type": "missed", "limit": 5,
                ]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["phone", "calls", "list", "--call-type", "lost"]))
    }

    func testCall() throws {
        XCTAssertEqual(
            try parsedCall("phone", "call", "+15551234567"),
            ToolCall(tool: "phone_call", arguments: ["phoneNumber": "+15551234567"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["phone", "call"]))
        XCTAssertTrue(Root.helpMessage(for: PhoneCommand.Call.self).contains("shows a window"))
    }

    func testCallsText() throws {
        let result = try JSONText(
            parsing: #"""
                {"name":"Call History","numberOfItems":2,"itemListElement":[
                {"@id":"1","name":"Ann","phoneNumber":"+1555","callType":"missed","date":"2026-12-01T12:00:00Z",
                "duration":"0s","durationSeconds":0,"serviceProvider":"x"},
                {"@id":"2","phoneNumber":"+1666","callType":"incoming","date":"2026-12-01T11:00:00Z",
                "duration":"1m 5s"}]}
                """#
        )
        XCTAssertEqual(
            PhoneCommand.Calls.List.text(for: result, style: .plain),
            """
            Ann  missed  \(LocalTime.text("2026-12-01T12:00:00Z"))  0s  +1555
            +1666  incoming  \(LocalTime.text("2026-12-01T11:00:00Z"))  1m 5s  +1666
            """
        )
    }

    func testCallText() throws {
        let result = try JSONText(
            parsing: #"{"@type":"CommunicateAction","description":"The system asked.","recipient":{"telephone":"1"}}"#
        )
        XCTAssertEqual(PhoneCommand.Call.text(for: result, style: .plain), "The system asked.")
    }
}
