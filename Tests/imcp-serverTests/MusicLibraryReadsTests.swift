import Foundation
import MCP
import MusicKit
import XCTest

/// These tests read made-up libraries, never the one on this Mac.
final class MusicLibraryReadsTests: XCTestCase {
    private func track(
        _ id: String,
        _ name: String,
        artist: String = "",
        day: Double? = nil,
        catalogID: String? = nil,
        rating: String? = nil,
        inLibrary: Bool = true,
        mediaKind: MusicLibrarySnapshot.Track.MediaKind = .song
    ) -> MusicLibrarySnapshot.Track {
        .init(
            id: id,
            name: name,
            artist: artist,
            album: "",
            genre: "",
            dateAdded: day.map { Date(timeIntervalSince1970: $0 * 86400) },
            catalogID: catalogID,
            contentRating: rating,
            inLibrary: inLibrary,
            mediaKind: mediaKind
        )
    }

    private func playlist(_ id: String, _ kind: String, in parentID: String? = nil, _ trackIDs: [String] = [])
        -> MusicLibrarySnapshot.Playlist
    {
        .init(id: id, name: "Name \(id)", kind: kind, parentID: parentID, trackIDs: trackIDs)
    }

    private var library: MusicLibrarySnapshot {
        let tracks = [
            track("A", "Alpha", artist: "Björk", day: 1, catalogID: "100", rating: "explicit"),
            track("B", "Beta", artist: "Bjork Trio", day: 3, catalogID: "200", rating: "clean"),
            track("C", "Gamma", artist: "Other", day: 2),
            track("D", "Delta", day: 4, catalogID: "400", inLibrary: false),
            track("E", "Epsilon"),
            track("V", "Video", artist: "Björk", day: 5, catalogID: "500", rating: "explicit", mediaKind: .musicVideo),
            track("W", "Podcast", day: 6, mediaKind: .other),
        ]
        return .init(
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            playlists: [
                playlist("P1", "user", in: "F2", ["A", "A", "D", "V"]), playlist("P2", "smart", ["A"]),
                playlist("F1", "folder"), playlist("F2", "folder", in: "F1"), playlist("S", "system", ["A"]),
            ]
        )
    }

    private func ids(_ arguments: [String: Value]) throws -> [String] {
        let page = try MusicLibraryQuery(arguments).page(of: library).objectValue
        return (page?["tracks"]?.arrayValue ?? []).compactMap { $0.objectValue?["id"]?.stringValue }
    }

    func testTheReadToolsOnlyRead() {
        let tools = MusicService.shared.tools
        for name in ["music_playlists_list", "music_folders_list", "music_playlist_tracks", "music_library_tracks"] {
            XCTAssertEqual(tools.filter { $0.name == name }.map(\.isWrite), [false], name)
        }
    }

    func testSongsAreNewestFirstWithoutPlaylistOnlyOnes() throws {
        XCTAssertEqual(try ids([:]), ["B", "C", "A", "E"])
        XCTAssertEqual(try ids(["includePlaylistOnly": true]), ["D", "B", "C", "A", "E"])
    }

    func testOnlySongsAreListedAndCounted() throws {
        let page = try XCTUnwrap(MusicLibraryQuery(["includePlaylistOnly": true]).page(of: library).objectValue)
        XCTAssertEqual(page["total"], 5)
        XCTAssertEqual(page["libraryTrackCount"], 4)
        XCTAssertEqual(try ids(["catalogIDs": ["500"]]), [])
        XCTAssertEqual(try ids(["artist": "Björk", "explicit": true]), ["A"])
    }

    func testFiltersNarrowTheSongs() throws {
        XCTAssertEqual(try ids(["artist": "BJORK"]), ["B"])
        XCTAssertEqual(try ids(["name": "a", "artist": ""]), ["B", "C", "A"])
        XCTAssertEqual(try ids(["catalogIDs": ["100", "400"]]), ["A"])
        XCTAssertEqual(try ids(["explicit": true]), ["A"])
        XCTAssertEqual(try ids(["explicit": false]), ["B", "C", "E"])
        // A song added at the start counts, one added at the end doesn't, and one without a date matches neither.
        XCTAssertEqual(
            try ids(["addedAfter": "1970-01-02T00:00:00Z", "addedBefore": "1970-01-04T00:00:00Z"]),
            ["C", "A"]
        )
    }

    func testPagesEndWithANullOffset() throws {
        func page(_ arguments: [String: Value]) throws -> [String: Value] {
            try XCTUnwrap(MusicLibraryQuery(arguments).page(of: library).objectValue)
        }
        let first = try page(["limit": 3])
        XCTAssertEqual(first["total"], 4)
        XCTAssertEqual(first["libraryTrackCount"], 4)
        XCTAssertEqual(first["nextOffset"], 3)
        let last = try page(["limit": 3, "offset": 3])
        XCTAssertEqual(last["tracks"]?.arrayValue?.count, 1)
        XCTAssertEqual(last["nextOffset"], .null)
        XCTAssertEqual(try page(["limit": 4])["nextOffset"], .null)
    }

    func testAnOffsetThatWouldOverflowIsRefused() throws {
        XCTAssertThrowsError(try MusicLibraryQuery(["offset": .int(.max)]))
        XCTAssertThrowsError(try MusicLibraryQuery(["offset": .int(.max - 9), "limit": 10]))
        let last = try MusicLibraryQuery(["offset": .int(.max - 10), "limit": 10]).page(of: library)
        XCTAssertEqual(last.objectValue?["tracks"], [])
        XCTAssertEqual(last.objectValue?["nextOffset"], .null)
    }

    func testBadArgumentsAreRefused() {
        for arguments: [String: Value] in [
            ["limit": 0], ["limit": 1001], ["limit": 1.5], ["offset": -1], ["offset": "1"],
            ["addedAfter": "yesterday"], ["artist": 1], ["explicit": "yes"], ["includePlaylistOnly": 1],
            ["catalogIDs": "100"], ["catalogIDs": ["pl.u-abc"]], ["catalogIDs": [100]],
            ["catalogIDs": .array((0 ... MusicLibraryQuery.maximumCatalogIDs).map { .string(String($0)) })],
            // Repeats count toward the limit.
            ["catalogIDs": .array(Array(repeating: "100", count: MusicLibraryQuery.maximumCatalogIDs + 1))],
        ] {
            XCTAssertThrowsError(try MusicLibraryQuery(arguments), "\(arguments)")
        }
        XCTAssertNoThrow(try MusicLibraryQuery(["limit": .null, "artist": .null, "catalogIDs": .null]))
    }

    func testDatesMustBeOnTheCalendarAndEndWithTheTime() throws {
        for key in ["addedAfter", "addedBefore"] {
            for raw in [
                "2026-02-30T12:00:00Z", "2026-02-30", "2026-13-01T12:00:00Z", "2026-02-28T24:00:01Z",
                "2026-02-28T24:30", "2026-02-30T24:00:00Z", "2026-02-28T25:00:00Z",
                "2026-02-28T12:00:00Zjunk", "2026-02-28T12:00:00Z junk", "2026-02-28T12:00:00+02:00 noon",
                "2026-02-28junk",
            ] {
                XCTAssertThrowsError(try MusicLibraryQuery([key: .string(raw)]), "\(key): \(raw)")
            }
            for raw in [
                "2026-02-28T12:00:00Z", "2028-02-29T12:00:00.5+02:00", "2026-02-28", "2026-02-28 12:00",
                "2026-02-28T12:00:00",
            ] {
                XCTAssertNoThrow(try MusicLibraryQuery([key: .string(raw)]), "\(key): \(raw)")
            }
        }
        XCTAssertEqual(
            MusicLibraryQuery.date(fromISO8601String: "2026-02-28T12:00:00+02:00"),
            Date(timeIntervalSince1970: 1_772_272_800)
        )
        // A day can end at 24:00, as in the other tools.
        XCTAssertEqual(
            MusicLibraryQuery.date(fromISO8601String: "2026-02-28T24:00:00Z"),
            MusicLibraryQuery.date(fromISO8601String: "2026-03-01T00:00:00Z")
        )
    }

    func testRepeatedCatalogIDsAreMerged() throws {
        let repeated = Array(repeating: Value.string("100"), count: MusicLibraryQuery.maximumCatalogIDs - 1) + ["200"]
        XCTAssertEqual(try MusicLibraryQuery.catalogIDs(from: .array(repeated)), ["100", "200"])
        XCTAssertEqual(try ids(["catalogIDs": .array(repeated)]), ["B", "A"])
    }

    func testASongListsThePlaylistsTheUserFilledOnce() throws {
        let page = try MusicLibraryQuery(["catalogIDs": ["100"]]).page(of: library)
        XCTAssertEqual(
            page.objectValue?["tracks"]?.arrayValue?.first?.objectValue?["playlists"],
            [["id": "P1", "name": "Name P1"]]
        )
    }

    func testFoldersFormATreeWithoutSystemPlaylists() {
        XCTAssertEqual(
            library.folderTree,
            [
                "folders": [
                    [
                        "id": "F1", "name": "Name F1", "parentID": .null, "playlists": [],
                        "folders": [
                            [
                                "id": "F2", "name": "Name F2", "parentID": "F1", "folders": [],
                                "playlists": [["id": "P1", "name": "Name P1", "kind": "user", "trackCount": 4]],
                            ]
                        ],
                    ]
                ],
                "topLevelPlaylists": [["id": "P2", "name": "Name P2", "kind": "smart", "trackCount": 1]],
            ]
        )
    }

    func testPlaylistTracksGetTheirLibraryDetails() {
        let plain = MusicPlaylistTrack(id: "D", name: "Delta", artist: "", album: "", duration: 1)
        let detailed = plain.adding(library.tracks["D"])
        XCTAssertEqual(detailed.catalogID, "400")
        XCTAssertEqual(detailed.dateAdded, "1970-01-05T00:00:00Z")
        XCTAssertEqual(detailed.inLibrary, false)
        XCTAssertNil(plain.adding(nil).inLibrary)
        // A music video in a playlist keeps its library details too.
        let video = MusicPlaylistTrack(id: "V", name: "Video", artist: "", album: "", duration: 1).adding(
            library.tracks["V"]
        )
        XCTAssertEqual(video.catalogID, "500")
        XCTAssertEqual(video.contentRating, "explicit")
    }

    func testAFailedReadTellsTheClientWhatToDo() throws {
        struct LoadFailed: LocalizedError {
            var errorDescription: String? { "The library file is damaged." }
        }
        func text(_ error: MusicLibraryError) throws -> String? {
            let result = try CallTool.Result(toolError: error)
            XCTAssertEqual(result.isError, true)
            guard case .text(let text, _, _) = result.content.first else { return nil }
            return text
        }
        for status: MusicAuthorization.Status in [.denied, .restricted] {
            XCTAssertEqual(
                try text(.loadFailure(LoadFailed(), authorization: status)),
                "Error: iMCP doesn't have access to the Music library. Allow iMCP in System Settings > Privacy & Security > Media & Apple Music."
            )
        }
        XCTAssertEqual(
            try text(.loadFailure(LoadFailed(), authorization: .authorized)),
            "Error: iMCP can't read the Music library: The library file is damaged."
        )
        XCTAssertEqual(
            try text(.invalid("offset must be a non-negative integer")),
            "Error: Invalid argument: offset must be a non-negative integer"
        )
    }
}
