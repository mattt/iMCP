import Foundation
import MCP
import XCTest

final class MusicCommandTests: XCTestCase {
    // MARK: - Parsing

    func testPlayback() throws {
        XCTAssertEqual(try parsedCall("music", "status"), ToolCall(tool: "music_now_playing"))
        let actions: [String: Value] = [
            "play": "play", "pause": "pause", "toggle": "playpause", "next": "next", "previous": "previous",
            "stop": "stop",
        ]
        for (verb, action) in actions {
            XCTAssertEqual(
                try parsedCall("music", verb),
                ToolCall(tool: "music_control", arguments: ["action": action])
            )
        }
        XCTAssertEqual(
            try parsedCall("music", "seek", "90.5"),
            ToolCall(tool: "music_control", arguments: ["action": "seek", "position": .double(90.5)])
        )
        for seconds in ["nan", "inf", "soon"] {
            XCTAssertThrowsError(try Root.parseAsRoot(["music", "seek", seconds]), seconds)
        }
    }

    func testSearch() throws {
        XCTAssertEqual(
            try parsedCall("music", "search", "Kind of Blue"),
            ToolCall(tool: "music_catalog_search", arguments: ["term": "Kind of Blue"])
        )
        XCTAssertEqual(
            try parsedCall(
                "music",
                "search",
                "Miles",
                "--type",
                "albums",
                "--type",
                "musicVideos",
                "-L",
                "5",
                "--offset",
                "10",
                "--include-top-results"
            ).arguments,
            [
                "term": "Miles", "types": ["albums", "musicVideos"], "limit": 5, "offset": 10,
                "includeTopResults": true,
            ]
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["music", "search", "Miles", "--type", "books"]))
    }

    func testPlaylistsAndFolders() throws {
        XCTAssertEqual(try parsedCall("music", "playlists", "list"), ToolCall(tool: "music_playlists_list"))
        XCTAssertEqual(try parsedCall("music", "folders", "list"), ToolCall(tool: "music_folders_list"))
        XCTAssertEqual(
            try parsedCall("music", "playlists", "view", "0123456789ABCDEF", "--limit", "50", "--offset", "100"),
            ToolCall(
                tool: "music_playlist_tracks",
                arguments: ["id": "0123456789ABCDEF", "limit": 50, "offset": 100]
            )
        )
        XCTAssertEqual(
            try parsedCall("music", "playlists", "create", "Road Trip", "--description", "North"),
            ToolCall(
                tool: "music_playlist_create",
                arguments: ["name": "Road Trip", "description": "North"]
            )
        )
        XCTAssertEqual(
            try parsedCall(
                "music",
                "playlists",
                "add",
                "0123456789ABCDEF",
                "--track-id",
                "T1",
                "--catalog-id",
                "C1",
                "--catalog-id",
                "C2"
            ),
            ToolCall(
                tool: "music_playlist_add_tracks",
                arguments: ["id": "0123456789ABCDEF", "trackIDs": ["T1"], "catalogIDs": ["C1", "C2"]]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["music", "playlists", "add", "0123456789ABCDEF"]))
    }

    func testLibraryList() throws {
        XCTAssertEqual(try parsedCall("music", "library", "list"), ToolCall(tool: "music_library_tracks"))
        XCTAssertEqual(
            try parsedCall(
                "music",
                "library",
                "list",
                "--added-after",
                "2026-01-01",
                "--added-before",
                "2026-02-01T09:00:00",
                "--artist",
                "Nina",
                "--album",
                "Wild",
                "--genre",
                "Jazz",
                "--name",
                "Lilac",
                "--catalog-id",
                "1",
                "--catalog-id",
                "2",
                "--no-explicit",
                "--include-playlist-only",
                "-L",
                "20",
                "--offset",
                "40"
            ),
            ToolCall(
                tool: "music_library_tracks",
                arguments: [
                    "addedAfter": "2026-01-01", "addedBefore": "2026-02-01T09:00:00", "artist": "Nina",
                    "album": "Wild", "genre": "Jazz", "name": "Lilac", "catalogIDs": ["1", "2"],
                    "explicit": false, "includePlaylistOnly": true, "limit": 20, "offset": 40,
                ]
            )
        )
        XCTAssertEqual(try parsedCall("music", "library", "list", "--explicit").arguments, ["explicit": true])
    }

    func testLibraryAdd() throws {
        XCTAssertEqual(
            try parsedCall("music", "library", "add", "1", "2", "--type", "musicVideo"),
            ToolCall(
                tool: "music_library_add",
                arguments: ["items": [["id": "1", "type": "musicVideo"], ["id": "2", "type": "musicVideo"]]]
            )
        )
        for arguments in [[], ["1"], ["--type", "song"], ["1", "--type", "song", "--input", "-"]] {
            XCTAssertThrowsError(try Root.parseAsRoot(["music", "library", "add"] + arguments), "\(arguments)")
        }
    }

    func testLibraryAddReadsItemsFromAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"[{"id":"1","type":"song"},{"id":"2","type":"album"}]"#.utf8).write(to: url)
        XCTAssertEqual(
            try parsedCall("music", "library", "add", "--input", url.path).arguments,
            ["items": [["id": "1", "type": "song"], ["id": "2", "type": "album"]]]
        )
        try Data(#"{"id":"1"}"#.utf8).write(to: url)
        XCTAssertThrowsError(try parsedCall("music", "library", "add", "--input", url.path))
    }

    func testHelpSaysWhatChanges() {
        XCTAssertTrue(Root.helpMessage(for: MusicCommand.Library.Add.self).contains("changes your library"))
        for command: any ToolCommand.Type in [MusicCommand.Play.self, MusicCommand.Stop.self, MusicCommand.Seek.self] {
            XCTAssertTrue(Root.helpMessage(for: command).contains("changes what the Mac plays"))
        }
    }

    // MARK: - Text

    func testStatusText() throws {
        let playing = try JSONText(
            parsing: #"""
                {"album":"Kind of Blue","artist":"Miles Davis","duration":562.9,"position":61.2,"state":"playing",
                "title":"So What"}
                """#
        )
        XCTAssertEqual(
            MusicCommand.Status.text(for: playing, style: .plain),
            """
            So What
            Miles Davis - Kind of Blue
            playing 1:01 of 9:22
            """
        )
        let radio = try JSONText(
            parsing: #"{"state":"playing","title":"Radio","artist":"","duration":0,"position":80}"#
        )
        XCTAssertEqual(MusicCommand.Status.text(for: radio, style: .plain), "Radio\nplaying 1:20")
        let stopped = try JSONText(parsing: #"{"state":"stopped","title":"","duration":0,"position":0}"#)
        XCTAssertEqual(MusicCommand.Status.text(for: stopped, style: .plain), "Nothing is playing.")
        let play: any ToolCommand.Type = MusicCommand.Play.self
        XCTAssertEqual(play.text(for: .bool(true), style: .plain), "")
    }

    func testSearchText() throws {
        let result = try JSONText(
            parsing: #"""
                [{"id":"1","type":"album","title":"Kind of Blue","artistName":"Miles Davis","url":"https://x"},
                {"id":"2","type":"artist","title":"Miles Davis"}]
                """#
        )
        XCTAssertEqual(
            MusicCommand.Search.text(for: result, style: .plain),
            """
            Kind of Blue  Miles Davis  album  1
            Miles Davis  artist  2
            """
        )
    }

    func testPlaylistText() throws {
        let list = try JSONText(parsing: #"[{"id":"A1","name":"Mix","kind":"user","trackCount":1,"parentID":"F1"}]"#)
        XCTAssertEqual(MusicCommand.Playlists.List.text(for: list, style: .plain), "Mix  user  1 track  A1")

        let tracks = try JSONText(
            parsing: #"""
                {"id":"A1","name":"Mix","total":1,"offset":0,"nextOffset":null,
                "tracks":[{"id":"T1","name":"So What","artist":"Miles Davis","album":"Kind of Blue","duration":562.9}]}
                """#
        )
        let line = "So What  Miles Davis  Kind of Blue  T1"
        XCTAssertEqual(MusicCommand.Playlists.View.text(for: tracks, style: .plain), line)
        XCTAssertEqual(MusicCommand.Library.List.text(for: tracks, style: .plain), line)
    }

    func testFolderText() throws {
        let result = try JSONText(
            parsing: #"""
                {"folders":[{"id":"F1","name":"Jazz","parentID":null,
                "playlists":[{"id":"P1","name":"Bop","kind":"user","trackCount":3}],
                "folders":[{"id":"F2","name":"Live","parentID":"F1","playlists":[],"folders":[]}]}],
                "topLevelPlaylists":[{"id":"P2","name":"Mix","kind":"smart","trackCount":0}]}
                """#
        )
        XCTAssertEqual(
            MusicCommand.Folders.List.text(for: result, style: .plain),
            """
            Jazz/  F1
              Live/  F2
              Bop  user  3 tracks  P1
            Mix  smart  0 tracks  P2
            """
        )
    }

    func testLibraryAddText() throws {
        let result = try JSONText(
            parsing: #"""
                [{"id":"1","type":"song","status":"added","title":"So What","artistName":"Miles Davis"},
                {"id":"2","type":"song","status":"failed","error":"No such song"}]
                """#
        )
        XCTAssertEqual(
            MusicCommand.Library.Add.text(for: result, style: .plain),
            """
            So What  Miles Davis  added  1
            failed  2
              No such song
            """
        )
    }
}

/// Runs the commands against the stub app.
@MainActor
final class MusicCommandOutputTests: XCTestCase {
    func testLibraryAddFailsWhenAnItemIsNotAdded() async throws {
        let app = try StubApp { call in
            let id = call.arguments?["items"]?.arrayValue?.first?.objectValue?["id"]?.stringValue ?? ""
            let text = #"[{"id":"1","type":"song","status":"added"},{"id":"2","type":"song","status":"\#(id)"}]"#
            return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        for (status, code) in ["alreadyInLibrary": 0, "failed": 1, "unconfirmed": 1, "notSent": 1] as [String: Int32] {
            let text = await runner.run("music", "library", "add", status, "--type", "song")
            let json = await runner.run("music", "library", "add", status, "--type", "song", "--json")
            for outcome in [text, json] {
                XCTAssertEqual(outcome.exitCode, code, status)
                XCTAssertTrue(outcome.text.contains(status), "The result is printed first")
            }
        }
    }

    func testListsSayWhenTheyReachTheLimit() async throws {
        let app = try StubApp { call in
            let count = call.arguments?["limit"]?.intValue ?? 10
            let items = (0 ..< count).map { #"{"id":"\#($0)","type":"song","title":"A"}"# }
            let text = "[\(items.joined(separator: ",")),{\"id\":\"x\",\"type\":\"album\"}]"
            return CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: false)
        }
        defer { app.stop() }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let byDefault = await runner.run("music", "search", "x")
        XCTAssertEqual(
            byDefault.errors,
            "There can be more results, because the limit is 10. Use a larger --limit to see them.\n"
        )
        let most = await runner.run("music", "search", "x", "--limit", "50")
        XCTAssertEqual(most.errors, "There can be more results, because the limit is 50.\n")
        let json = await runner.run("music", "search", "x", "--json")
        XCTAssertEqual(json.errors, "")
        let list = JSONText.object([.init(key: "itemListElement", value: .array([.null, .null]))])
        let calls = try XCTUnwrap(try Root.parseAsRoot(["phone", "calls", "list"]) as? PhoneCommand.Calls.List)
        XCTAssertNil(calls.limitNote(for: list))
    }
}
