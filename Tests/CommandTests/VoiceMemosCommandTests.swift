import Foundation
import MCP
import XCTest

final class VoiceMemosCommandTests: XCTestCase {
    func testList() throws {
        XCTAssertEqual(try parsedCall("voice-memos", "list"), ToolCall(tool: "voice_memos_fetch"))
        XCTAssertEqual(
            try parsedCall(
                "voice-memos",
                "list",
                "--query",
                "interview",
                "--folder",
                "Work",
                "--start",
                "2026-12-01",
                "--end",
                "2026-12-02T09:30:00",
                "--recently-deleted",
                "-L",
                "5",
                "--cursor",
                "c1"
            ),
            ToolCall(
                tool: "voice_memos_fetch",
                arguments: [
                    "query": "interview", "folder": "Work", "start": "2026-12-01", "end": "2026-12-02T09:30:00",
                    "recentlyDeleted": true, "limit": 5, "cursor": "c1",
                ]
            )
        )
    }

    func testTranscriptAndAudio() throws {
        XCTAssertEqual(
            try parsedCall("voice-memos", "transcript", "ABC"),
            ToolCall(tool: "voice_memo_transcript_fetch", arguments: ["id": "ABC"])
        )
        XCTAssertEqual(
            try parsedCall("voice-memos", "transcript", "ABC", "--timestamps").arguments,
            ["id": "ABC", "timestamps": true]
        )
        XCTAssertEqual(
            try parsedCall("voice-memos", "audio", "ABC", "--max-bytes", "1000", "-o", "a.m4a"),
            ToolCall(tool: "voice_memo_audio_fetch", arguments: ["id": "ABC", "maxBytes": 1000])
        )
    }

    func testListText() throws {
        let result = try JSONText(
            parsing: #"""
                {"name":"Voice Memos","itemListElement":[
                {"@id":"A","title":"Interview","folder":"Work","date":"2026-12-01T12:00:00Z","duration":"1m 5s",
                "durationSeconds":65,"transcribed":true,"hasAudio":true},{"@id":"B","hasAudio":false}]}
                """#
        )
        XCTAssertEqual(
            VoiceMemosCommand.List.text(for: result, style: .plain),
            """
            Interview  Work  \(LocalTime.text("2026-12-01T12:00:00Z"))  1m 5s  transcribed  A
            (no title)  no audio  B
            """
        )
    }

    func testTranscriptText() throws {
        let plain = try JSONText(parsing: #"{"@id":"A","text":"Hello there","inLanguage":"en-US"}"#)
        XCTAssertEqual(VoiceMemosCommand.Transcript.text(for: plain, style: .plain), "Hello there")
        let timed = try JSONText(
            parsing: #"""
                {"@id":"A","text":"Hello there","segment":[{"text":"Hello","start":0,"end":0.5},{"text":"there"}]}
                """#
        )
        XCTAssertEqual(VoiceMemosCommand.Transcript.text(for: timed, style: .plain), "0-0.5  Hello\nthere")
    }
}

/// Runs the commands against the stub app.
@MainActor
final class VoiceMemosOutputTests: XCTestCase {
    func testAudioIsWrittenToAFile() async throws {
        let audio = Data((0 ..< 5000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let app = try StubApp { _ in
            CallTool.Result(
                content: [
                    .audio(data: audio.base64EncodedString(), mimeType: "audio/mp4", annotations: nil, _meta: nil)
                ],
                isError: false
            )
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let outcome = await runner.run("voice-memos", "audio", "ABC", "-o", url.path)
        XCTAssertEqual(outcome.exitCode, 0, outcome.errors)
        XCTAssertEqual(try Data(contentsOf: url), audio)
    }
}
