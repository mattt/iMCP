import ArgumentParser
import Foundation
import MCP
import XCTest

@MainActor
final class PhotosCommandTests: XCTestCase {
    private var app: StubApp!

    override func tearDown() async throws {
        app?.stop()
        app = nil
    }

    /// The service makes its tools without access to the Photos library.
    func testCommandsMatchTheTools() throws {
        let tools = PhotosService.shared.tools
        // Only an image that iMCP writes to its own container can be at full size.
        try assertCommands(of: PhotosCommand.self, match: tools, unused: ["photo_image_fetch": ["fullSize"]])
        XCTAssertEqual(
            PhotosCommand.MediaType.allCases.map(\.rawValue),
            try schemaChoices("mediaType", of: "photos_fetch", in: tools)
        )
        XCTAssertEqual(
            PhotosCommand.List.Subtype.allCases.map(\.rawValue),
            try schemaChoices("subtypes", of: "photos_fetch", in: tools)
        )
        XCTAssertEqual(
            PhotosCommand.Albums.List.Kind.allCases.map(\.rawValue),
            try schemaChoices("kind", of: "photos_albums_list", in: tools)
        )
        XCTAssertEqual(PhotosCommand.Save.maximumDataLength, maxSaveDataBytes)
    }

    // MARK: - Parsing

    func testAlbums() throws {
        XCTAssertEqual(try parsedCall("photos", "albums", "list"), ToolCall(tool: "photos_albums_list"))
        XCTAssertEqual(
            try parsedCall(
                "photos",
                "albums",
                "list",
                "--folder",
                "Travel",
                "--query",
                "beach",
                "--kind",
                "album",
                "--kind",
                "sharedAlbum",
                "-L",
                "3",
                "--cursor",
                "c"
            ),
            ToolCall(
                tool: "photos_albums_list",
                arguments: [
                    "folder": "Travel", "query": "beach", "kind": ["album", "sharedAlbum"], "limit": 3, "cursor": "c",
                ]
            )
        )
    }

    func testList() throws {
        XCTAssertEqual(try parsedCall("photos", "list"), ToolCall(tool: "photos_fetch"))
        XCTAssertEqual(
            try parsedCall(
                "photos",
                "list",
                "--album",
                "Travel",
                "--start",
                "2026-07-01",
                "--end",
                "2026-07-31T12:00:00",
                "--media-type",
                "photo",
                "--subtype",
                "screenshot",
                "--subtype",
                "livePhoto",
                "--favorite",
                "--query",
                "sea",
                "--latitude",
                "-45.5",
                "--longitude",
                "-122.6",
                "--radius",
                "500",
                "--limit",
                "2",
                "--cursor",
                "c"
            ),
            ToolCall(
                tool: "photos_fetch",
                arguments: [
                    "album": "Travel", "start": "2026-07-01", "end": "2026-07-31T12:00:00", "mediaType": "photo",
                    "subtypes": ["screenshot", "livePhoto"], "favorite": true, "query": "sea",
                    "near": ["latitude": .double(-45.5), "longitude": .double(-122.6), "radius": .double(500)],
                    "limit": 2, "cursor": "c",
                ]
            )
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["photos", "list", "--latitude", "1", "--longitude", "2"]))
    }

    func testPick() throws {
        XCTAssertEqual(try parsedCall("photos", "pick"), ToolCall(tool: "photos_pick"))
        XCTAssertEqual(
            try parsedCall("photos", "pick", "--query", "dog", "--limit", "5", "--media-type", "video"),
            ToolCall(tool: "photos_pick", arguments: ["query": "dog", "limit": 5, "mediaType": "video"])
        )
        XCTAssertTrue(PhotosCommand.Pick.configuration.discussion.contains("shows a window"))
    }

    func testImagesAlwaysComeBackInTheResult() throws {
        XCTAssertEqual(
            try parsedCall("photos", "image", "A/L0/001"),
            ToolCall(tool: "photo_image_fetch", arguments: ["id": "A/L0/001", "output": "image"])
        )
        XCTAssertEqual(
            try parsedCall("photos", "image", "A", "--max-dimension", "4096", "--original", "-o", "a.jpg"),
            ToolCall(
                tool: "photo_image_fetch",
                arguments: ["id": "A", "maxDimension": 4096, "original": true, "output": "image"]
            )
        )
        XCTAssertEqual(
            try parsedCall("photos", "contact-sheet", "A", "B"),
            ToolCall(tool: "photos_contact_sheet", arguments: ["ids": ["A", "B"], "output": "image"])
        )
        XCTAssertThrowsError(try Root.parseAsRoot(["photos", "contact-sheet"]))
        XCTAssertThrowsError(try Root.parseAsRoot(["photos", "contact-sheet", "A", "--json"]))
        XCTAssertThrowsError(try Root.parseAsRoot(["photos", "image", "A", "--json"]))
    }

    // MARK: - Saving

    func testSaveFromASharedFolder() throws {
        XCTAssertEqual(
            try parsedCall(
                "photos",
                "save",
                "Downloads/a.heic",
                "--filename",
                "b.heic",
                "--date-created",
                "2026-07-04T21:00:00",
                "--latitude",
                "-1.5",
                "--longitude",
                "2"
            ),
            ToolCall(
                tool: "photos_save",
                arguments: [
                    "path": "Downloads/a.heic", "filename": "b.heic", "dateCreated": "2026-07-04T21:00:00",
                    "location": ["latitude": .double(-1.5), "longitude": .double(2)],
                ]
            )
        )
        for arguments in [[], ["D/a", "--input", "a"], ["D/a", "--latitude", "1"]] {
            XCTAssertThrowsError(try Root.parseAsRoot(["photos", "save"] + arguments), "\(arguments)")
        }
    }

    func testSaveFromAFileOrStandardInput() async throws {
        app = try StubApp { _ in
            CallTool.Result(content: [.text(text: "{}", annotations: nil, _meta: nil)], isError: false)
        }
        var runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let bytes = Data([0xFF, 0xD8, 0xFF])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try bytes.write(to: url)

        let file = await runner.run("photos", "save", "--input", url.path)
        XCTAssertEqual(file.exitCode, 0, file.errors)
        runner.input = bytes
        let pipe = await runner.run("photos", "save", "--input", "-")
        XCTAssertEqual(pipe.exitCode, 0, pipe.errors)
        XCTAssertEqual(
            app.calls.map(\.arguments),
            [
                ["data": .string(bytes.base64EncodedString()), "filename": .string(url.lastPathComponent)],
                ["data": .string(bytes.base64EncodedString())],
            ]
        )

        runner.input = Data(count: PhotosCommand.Save.maximumDataLength + 1)
        let large = await runner.run("photos", "save", "--input", "-")
        XCTAssertEqual(large.exitCode, 1)
        XCTAssertTrue(large.errors.contains("larger than 7 MB"), large.errors)
        let missing = await runner.run("photos", "save", "--input", "/nonexistent/file")
        XCTAssertEqual(missing.exitCode, 1)
        XCTAssertEqual(app.calls.count, 2)
    }

    // MARK: - Text

    func testListText() throws {
        let id = "0A1B2C3D-0000-0000-0000-000000000000/L0/001"
        let value = try JSONText(
            parsing: #"""
                {"@context":"https://schema.org","@type":"ItemList","itemListElement":[
                {"@id":"\#(id)","@type":"ImageObject","height":3024,"name":"Screenshot 2026-12-26 at 10.00.00 AM.png"},
                {"@id":"2","@type":"VideoObject"}],"name":"Photos","nextCursor":"x_y","numberOfItems":2}
                """#
        )
        XCTAssertEqual(
            PhotosCommand.List.text(for: value, style: .plain),
            "Screenshot 2026-12-26 at 10.00.00 AM.png  height: 3024  \(id)\n2"
        )
        let terminal = PhotosCommand.List.text(for: value, style: TextStyle(width: 80)).split(separator: "\n")
        XCTAssertTrue(terminal[0].hasSuffix("…  \(id)"), "\(terminal[0])")
        XCTAssertTrue(terminal.allSatisfy { $0.count <= 80 })
        XCTAssertEqual(PhotosCommand.List.notes(for: value), ["There are more results. Add --cursor x_y to see them."])
    }

    func testCancelledPickExitsAsCancelled() async throws {
        let json = #"{"@type":"ItemList","cancelled":true,"itemListElement":[],"numberOfItems":0}"#
        app = try StubApp { _ in
            CallTool.Result(content: [.text(text: json, annotations: nil, _meta: nil)], isError: false)
        }
        let runner = CommandRunner(app: app, credential: try app.trustedCredential())
        let text = await runner.run("photos", "pick")
        XCTAssertEqual(text.exitCode, 2)
        XCTAssertEqual(text.text, "")
        XCTAssertEqual(text.errors, "imcp: Cancelled.\n")
        let raw = await runner.run("photos", "pick", "--json")
        XCTAssertEqual(raw.exitCode, 2)
        XCTAssertEqual(raw.text, json + "\n")
    }
}
