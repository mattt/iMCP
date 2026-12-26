import MCP
import XCTest

final class VoicemailCommandTests: XCTestCase {
    func testList() throws {
        XCTAssertEqual(try parsedCall("voicemail", "list"), ToolCall(tool: "voicemails_fetch"))
        XCTAssertEqual(
            try parsedCall(
                "voicemail",
                "list",
                "--sender",
                "+1555",
                "--start",
                "2026-12-01",
                "--end",
                "2026-12-02T09:30:00",
                "--type",
                "faceTimeAudio",
                "--mailbox",
                "all",
                "--limit",
                "5"
            ),
            ToolCall(
                tool: "voicemails_fetch",
                arguments: [
                    "sender": "+1555", "start": "2026-12-01", "end": "2026-12-02T09:30:00",
                    "type": "faceTimeAudio", "mailbox": "all", "limit": 5,
                ]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["voicemail", "list", "--mailbox", "sent"]))
    }

    func testTranscriptAndAudio() throws {
        XCTAssertEqual(
            try parsedCall("voicemail", "transcript", "42"),
            ToolCall(tool: "voicemail_transcript_fetch", arguments: ["id": "42"])
        )
        XCTAssertEqual(
            try parsedCall("voicemail", "audio", "42", "-o", "a.amr"),
            ToolCall(tool: "voicemail_audio_fetch", arguments: ["id": "42"])
        )
    }

    func testText() throws {
        let list = try JSONText(
            parsing: #"""
                {"name":"Voicemails","itemListElement":[
                {"@id":"42","sender":"+1555","date":"2026-12-01T12:00:00Z","duration":"12s","isRead":false,
                "transcribed":true,"hasAudio":true,"type":"carrierVoicemail","mailbox":"inbox"}]}
                """#
        )
        XCTAssertEqual(
            VoicemailCommand.List.text(for: list, style: .plain),
            "+1555  2026-12-01T12:00:00Z  12s  unread  transcribed  42"
        )
        let transcript = try JSONText(
            parsing: #"{"@id":"42","text":"Call me.\nBye.","confidence":0.9,"segment":[{"text":"Call"}]}"#
        )
        XCTAssertEqual(VoicemailCommand.Transcript.text(for: transcript, style: .plain), "Call me.\nBye.")
    }
}
