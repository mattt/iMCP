import AppKit
import Foundation
import MCP
import XCTest

/// These tests send no Apple events to Music, and use a private `UserDefaults` suite.
final class MusicPlaylistWritesTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MusicPlaylistWritesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - The setting

    func testEveryPlaylistWriteToolIsAWrite() {
        let tools = MusicService.shared.tools
        let names = Set(tools.map(\.name))
        XCTAssertTrue(MusicPlaylistWrites.toolNames.isSubset(of: names))
        XCTAssertEqual(
            MusicPlaylistWrites.toolNames,
            MusicService.shared.writeToolNames.subtracting(["music_control", "music_library_add"])
        )
        // Playlist writes follow the Music service's normal write switch.
        defaults.set(false, forKey: ServiceWrites.settingKey(forService: MusicService.shared.serviceID))
        let listed = Set(MusicService.shared.listedTools(defaults: defaults).map(\.name))
        XCTAssertTrue(listed.isDisjoint(with: MusicPlaylistWrites.toolNames))
        // The read tools stay available whatever the settings say.
        for name in ["music_playlists_list", "music_playlist_tracks", "music_folders_list", "music_library_tracks"] {
            XCTAssertEqual(tools.first { $0.name == name }?.isWrite, false, name)
        }
    }

    // MARK: - Arguments

    func testNamesAreTrimmedAndLimited() throws {
        XCTAssertEqual(try MusicPlaylistWrites.validatedName("  Road trip \n"), "Road trip")
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedName("   "))
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedName("a\u{0}b"))
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedName("a\tb"))
        XCTAssertThrowsError(
            try MusicPlaylistWrites.validatedName(
                String(repeating: "n", count: MusicPlaylistWrites.maximumNameLength + 1)
            )
        )
        XCTAssertNoThrow(
            try MusicPlaylistWrites.validatedName(String(repeating: "n", count: MusicPlaylistWrites.maximumNameLength))
        )
        XCTAssertNoThrow(
            try MusicPlaylistWrites.validatedDescription(
                String(repeating: "d", count: MusicPlaylistWrites.maximumDescriptionLength)
            )
        )
        XCTAssertThrowsError(
            try MusicPlaylistWrites.validatedDescription(
                String(repeating: "d", count: MusicPlaylistWrites.maximumDescriptionLength + 1)
            )
        )
    }

    func testTrackIDsAreUppercasedAndDeduplicated() throws {
        let ids = try MusicPlaylistWrites.validatedTrackIDs(
            from: .array(["0123456789abcdef", "0123456789ABCDEF", "FEDCBA9876543210"])
        )
        XCTAssertEqual(ids, ["0123456789ABCDEF", "FEDCBA9876543210"])
    }

    func testBadTrackIDsAreRefused() {
        let tooMany = Value.array(
            (0 ..< MusicPlaylistWrites.maximumTracks + 1).map { .string(String(format: "%016X", $0)) }
        )
        for value: Value? in [
            nil, .null, .string("0123456789ABCDEF"), .array([]), .array([.int(1)]), .array(["short"]),
            .array(["0123456789ABCDEG"]), .array(["0123456789ABCDEF0"]), .array(["\" & (do shell script \"id\") & \""]),
            tooMany,
        ] {
            XCTAssertThrowsError(try MusicPlaylistWrites.validatedTrackIDs(from: value), "\(String(describing: value))")
        }
        XCTAssertNoThrow(
            try MusicPlaylistWrites.validatedTrackIDs(
                from: .array((0 ..< MusicPlaylistWrites.maximumTracks).map { .string(String(format: "%016X", $0)) })
            )
        )
    }

    // MARK: - Scripts

    /// A playlist name that tries to end its string and run a command stays an argument.
    func testCallerTextReachesTheScriptOnlyAsAnArgument() throws {
        let hostile = "x\" & (do shell script \"id\") & \"\n\\"
        let call = MusicPlaylistScripts.createPlaylist(name: hostile)
        XCTAssertEqual(call.parameters, [.string(hostile), .string(""), .string("")])
        XCTAssertFalse(MusicPlaylistScripts.source.contains("do shell script"))

        let event = call.event()
        let arguments = try XCTUnwrap(event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)))
        XCTAssertEqual(arguments.atIndex(1)?.stringValue, hostile)

        let ids = ["0123456789ABCDEF", "FEDCBA9876543210"]
        let add = MusicPlaylistScripts.addTracks(playlistID: "AAAAAAAAAAAAAAAA", trackIDs: ids)
        XCTAssertEqual(add.name, "addtracks")
        XCTAssertEqual(add.parameters, [.string("AAAAAAAAAAAAAAAA"), .strings(ids), .strings(["", ""])])
        let list = try XCTUnwrap(add.event().paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.atIndex(2))
        XCTAssertEqual(list.numberOfItems, 2)
        XCTAssertEqual(list.atIndex(2)?.stringValue, "FEDCBA9876543210")
    }

    /// Deleting a playlist has one handler, and nothing removes a track from the library.
    func testNoHandlerDeletesPlaylistsOrRemovesFromTheLibrary() {
        let source = MusicPlaylistScripts.source
        XCTAssertFalse(source.contains("delete thePlaylist"))
        XCTAssertFalse(source.contains("delete (item 1 of matchingTracks)"))
        XCTAssertNil(MusicService.shared.tools.first { $0.name == "music_library_remove" })
    }

    /// A create whose answer was lost, asked for again, must not make a second playlist.
    func testARepeatedCreateReturnsTheFirstPlaylist() async throws {
        actor Maker {
            private(set) var count = 0
            func make(after delay: Duration) async throws -> Value {
                count += 1
                let id = "ID\(count)"
                try await Task.sleep(for: delay)
                return ["id": .string(id)]
            }
        }
        let maker = Maker()
        let creations = MusicCreations(patience: .milliseconds(100), defaults: defaults) { _, _ in nil }
        let request = MusicCreations.Request(kind: "playlist", name: "Mix", folderID: nil)

        // Music is slow to show it: the answer is pending, and the work goes on.
        let first = try await creations.create(request) { try await maker.make(after: .milliseconds(400)) }
        XCTAssertEqual(first.objectValue?["status"], "pending")
        try await Task.sleep(for: .milliseconds(600))
        let second = try await creations.create(request) { try await maker.make(after: .zero) }
        XCTAssertEqual(second.objectValue?["id"], "ID1")
        XCTAssertEqual(second.objectValue?["alreadyCreated"], true)
        var count = await maker.count
        XCTAssertEqual(count, 1)

        // Another place, or asking for another: each makes one.
        let inFolder = MusicCreations.Request(kind: "playlist", name: "Mix", folderID: "F")
        _ = try await creations.create(inFolder) { try await maker.make(after: .zero) }
        _ = try await creations.create(request, again: true) { try await maker.make(after: .zero) }
        count = await maker.count
        XCTAssertEqual(count, 3)
    }

    /// iMCP restarted after a create whose answer was lost, and the client asks again.
    func testARepeatedCreateAfterARestartFindsTheFirstPlaylist() async throws {
        let request = MusicCreations.Request(kind: "playlist", name: "Mix", folderID: "F")
        let before = MusicCreations(patience: .milliseconds(20), defaults: defaults) { _, _ in nil }
        _ = try await before.create(request) {
            try await Task.sleep(for: .seconds(60))
            return [:]
        }
        let made: @Sendable () async throws -> Value = {
            XCTFail("A second playlist was made.")
            return [:]
        }
        let unseen = MusicCreations(defaults: defaults) { _, _ in nil }
        let waiting = try await unseen.create(request, make: made)
        XCTAssertEqual(waiting.objectValue?["status"], "pending")
        let seen = MusicCreations(defaults: defaults) { _, _ in "ID1" }
        let found = try await seen.create(request, make: made)
        XCTAssertEqual(found.objectValue?["id"], "ID1")
        XCTAssertEqual(found.objectValue?["alreadyCreated"], true)
        // It never showed up, so it can be made after all.
        let later = try await unseen.create(request, now: Date() + 200) { ["id": "ID2"] }
        XCTAssertEqual(later.objectValue?["id"], "ID2")
    }

    func testAFailedCreateCanBeTriedAgain() async throws {
        let creations = MusicCreations(patience: .seconds(5), defaults: defaults) { _, _ in nil }
        let request = MusicCreations.Request(kind: "folder", name: "Mix", folderID: nil)
        do {
            _ = try await creations.create(request) { throw MusicPlaylistWriteError.failed("no") }
            XCTFail("The failure must reach the caller.")
        } catch {}
        try await Task.sleep(for: .milliseconds(50))
        let value = try await creations.create(request) { ["id": "A"] }
        XCTAssertNil(value.objectValue?["alreadyCreated"])
    }

    func testTheScriptCompilesWhereMusicIsInstalled() throws {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") != nil else {
            throw XCTSkip("Music isn't installed")
        }
        var errorInfo: NSDictionary?
        let script = try XCTUnwrap(NSAppleScript(source: MusicPlaylistScripts.source))
        XCTAssertTrue(script.compileAndReturnError(&errorInfo), String(describing: errorInfo))
    }

    // MARK: - Results

    func testAnswersAreShapedIntoValues() throws {
        func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
            let list = NSAppleEventDescriptor.list()
            for (index, item) in items.enumerated() { list.insert(item, at: index + 1) }
            return list
        }
        func text(_ string: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: string) }

        let answer = list([
            text("Road trip"), NSAppleEventDescriptor(int32: 3), NSAppleEventDescriptor(int32: 4),
            list([text("0123456789ABCDEF")]), list([text("FEDCBA9876543210")]),
        ])
        XCTAssertEqual(
            try MusicPlaylistResults.changed(from: answer, playlistID: "AAAAAAAAAAAAAAAA", changedKey: "added"),
            [
                "id": "AAAAAAAAAAAAAAAA", "name": "Road trip", "trackCountBefore": 3, "trackCountAfter": 4,
                "trackCount": 4, "added": ["0123456789ABCDEF"], "notFound": ["FEDCBA9876543210"],
            ]
        )
        XCTAssertThrowsError(try MusicPlaylistResults.changed(from: list([]), playlistID: "A", changedKey: "added"))
    }

    func testCatalogIDsAreNumericSongIDsWithoutRepeats() throws {
        XCTAssertEqual(try MusicPlaylistWrites.validatedCatalogIDs(from: nil), [])
        XCTAssertEqual(
            try MusicPlaylistWrites.validatedCatalogIDs(from: ["1440857781", " 1440857781", "310730204"]),
            ["1440857781", "310730204"]
        )
        for bad: Value in [["pl.u-abc"], ["i.B0xyz"], [""], [12], "1440857781", ["12a"]] {
            XCTAssertThrowsError(try MusicPlaylistWrites.validatedCatalogIDs(from: bad), "\(bad)")
        }
    }

    func testAnAdditionNeedsTrackOrCatalogIDsAndCapsThemTogether() throws {
        let track = "0123456789ABCDEF"
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedAddition(trackIDs: nil, catalogIDs: nil))
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedAddition(trackIDs: [], catalogIDs: nil))
        let catalogOnly = try MusicPlaylistWrites.validatedAddition(trackIDs: nil, catalogIDs: ["1440857781"])
        XCTAssertEqual(catalogOnly.tracks, [])
        XCTAssertEqual(catalogOnly.catalog, ["1440857781"])
        let both = try MusicPlaylistWrites.validatedAddition(trackIDs: [.string(track)], catalogIDs: ["1"])
        XCTAssertEqual(both.tracks, [track])
        // A catalog ID in trackIDs is still a catalog song.
        let mixed = try MusicPlaylistWrites.validatedAddition(
            trackIDs: [.string(track), "1451077338"],
            catalogIDs: nil
        )
        XCTAssertEqual(mixed.tracks, [track])
        XCTAssertEqual(mixed.catalog, ["1451077338"])
        let many: Value = .array((1 ... MusicPlaylistWrites.maximumTracks).map { .string(String($0)) })
        XCTAssertThrowsError(try MusicPlaylistWrites.validatedAddition(trackIDs: [.string(track)], catalogIDs: many))
    }

    /// New playlist entries go to the songs sent by exact catalog ID; one that Music shows under another ID
    /// is matched by order only at the end.
    func testNewEntriesAreMatchedByExactCatalogID() {
        XCTAssertEqual(MusicCatalogAdd.newEntries(before: ["A", "B"], after: ["A", "B", "C", "D"]), ["C", "D"])
        XCTAssertEqual(MusicCatalogAdd.newEntries(before: ["A", "B"], after: ["B", "C", "A"]), ["C"])
        let catalogIDs = ["C": "300", "D": "999", "E": "100"]
        var songs = ["100", "200", "300"].map { MusicCatalogAdd.Song(catalogID: $0) }
        // A live version in the playlist with the same title doesn't count: only catalog 100 is song 1.
        MusicCatalogAdd.assign(&songs, entries: ["C", "D", "E"], catalogID: { catalogIDs[$0] }, final: false)
        XCTAssertEqual(songs.map(\.trackID), ["E", nil, "C"])
        XCTAssertTrue(songs[1].isAwaited)
        MusicCatalogAdd.assign(&songs, entries: ["C", "D", "E"], catalogID: { catalogIDs[$0] }, final: true)
        XCTAssertEqual(songs[1].trackID, "D")
        XCTAssertEqual(songs[1].shownCatalogID, "999")

        var changed = MusicCatalogAdd.Song(catalogID: "1", trackID: "T", inLibraryBefore: false, inLibrary: true)
        changed.addedToPlaylist = true
        XCTAssertEqual(changed.value(finished: true).objectValue?["libraryChanged"], true)
        let kept = MusicCatalogAdd.Song(catalogID: "1", trackID: "T", inLibraryBefore: false, inLibrary: false)
        XCTAssertNil(kept.value(finished: true).objectValue?["libraryChanged"])
        XCTAssertEqual(kept.value(finished: true).objectValue?["status"], "added")
    }

    func testOrdersBecomePositions() throws {
        XCTAssertEqual(
            try MusicPlaylistOrder.positions(current: ["A", "B", "A", "C"], wanted: ["C", "A", "B", "A"]),
            [4, 1, 2, 3]
        )
        XCTAssertThrowsError(try MusicPlaylistOrder.positions(current: ["A", "B"], wanted: ["A", "A"]))
        XCTAssertThrowsError(try MusicPlaylistOrder.positions(current: ["A", "B"], wanted: ["A"]))

        func track(_ id: String, _ name: String, catalog: String?, days: Double) -> MusicLibrarySnapshot.Track {
            .init(
                id: id,
                name: name,
                artist: "",
                album: "",
                genre: "",
                dateAdded: Date(timeIntervalSince1970: days * 86400),
                catalogID: catalog,
                contentRating: nil,
                inLibrary: true,
                mediaKind: .song
            )
        }
        let tracks = [
            "A": track("A", "beta", catalog: "1", days: 3), "B": track("B", "Alpha", catalog: "2", days: 1),
            "C": track("C", "gamma", catalog: "1", days: 2),
        ]
        XCTAssertEqual(
            MusicPlaylistOrder.sorted(current: ["A", "B", "C"], by: .name, descending: false, tracks: tracks),
            [2, 1, 3]
        )
        XCTAssertEqual(
            MusicPlaylistOrder.sorted(current: ["A", "B", "C"], by: .dateAdded, descending: true, tracks: tracks),
            [1, 3, 2]
        )
        XCTAssertEqual(
            MusicPlaylistOrder.duplicatePositions(
                current: ["A", "B", "A", "C"],
                sameCatalogSong: false,
                tracks: tracks
            ),
            [3]
        )
        XCTAssertEqual(
            MusicPlaylistOrder.duplicatePositions(
                current: ["A", "B", "A", "C"],
                sameCatalogSong: true,
                tracks: tracks
            ),
            [3, 4]
        )
    }

    func testRebuildAndDeleteCallsCarryPositions() {
        XCTAssertEqual(
            MusicPlaylistScripts.rebuild(playlistID: "A", fromPosition: 2, positions: [5, 3, 4], expected: ["X", "Y"])
                .parameters,
            [.string("A"), .string("2"), .strings(["5", "3", "4"]), .strings(["X", "Y"])]
        )
        // Highest first, so each delete leaves the rest where they were. The order the positions came from goes
        // with them, so the script refuses a playlist that changed in between.
        XCTAssertEqual(
            MusicPlaylistScripts.deletePositions(playlistID: "A", positions: [2, 9, 4], expected: ["X"]).parameters,
            [.string("A"), .strings(["9", "4", "2"]), .strings(["X"])]
        )
    }

    func testCloudPlaylistsAreMatchedByGlobalIDThenNameThenDate() {
        let json = """
            {"data":[{"id":"p.1","attributes":{"name":"Mix","canEdit":true,"dateAdded":"2026-12-01T10:00:00Z","playParams":{"globalId":"pl.u-x"}}},
            {"id":"p.2","attributes":{"name":"Mix","canEdit":true,"dateAdded":"2026-12-12T10:00:00Z"}},
            {"id":"p.3","attributes":{"name":"Solo","canEdit":false}}],"next":"/v1/me/library/playlists?offset=100"}
            """
        let page = MusicCloudLibrary.parsePlaylists(Data(json.utf8))
        XCTAssertEqual(page.playlists.map(\.id), ["p.1", "p.2", "p.3"])
        XCTAssertEqual(page.next, "/v1/me/library/playlists?offset=100")
        func local(_ name: String, global: String? = nil, added: String? = nil) -> MusicLibrarySnapshot.Playlist {
            .init(
                id: "X",
                name: name,
                kind: "user",
                parentID: nil,
                trackIDs: [],
                dateAdded: added.flatMap { ISO8601DateFormatter().date(from: $0) },
                globalID: global
            )
        }
        XCTAssertEqual(MusicCloudLibrary.match(local("Other", global: "pl.u-x"), in: page.playlists)?.id, "p.1")
        XCTAssertEqual(MusicCloudLibrary.match(local("Solo"), in: page.playlists)?.id, "p.3")
        XCTAssertEqual(
            MusicCloudLibrary.match(local("Mix", added: "2026-12-12T10:01:00Z"), in: page.playlists)?.id,
            "p.2"
        )
        XCTAssertNil(MusicCloudLibrary.match(local("Mix"), in: page.playlists))
        XCTAssertNil(MusicCloudLibrary.match(local("Mix", added: "2026-06-01T00:00:00Z"), in: page.playlists))
    }

    /// #84: a script edit waits for songs still on their way, and songs sent after an edit wait for iCloud.
    func testScriptEditsAndAppleMusicAddsToOnePlaylistWaitForEachOther() async {
        var ledger = MusicCatalogAdd.InFlight()
        let start = Date()
        let playlist = "0123456789ABCDEF"
        ledger.sent(playlistID: playlist, catalogID: "1", countBefore: 0, jobID: "a", now: start)
        ledger.sent(playlistID: playlist, catalogID: "2", countBefore: 0, jobID: "a", now: start)
        ledger.sent(playlistID: "FEDCBA9876543210", catalogID: "1", countBefore: 0, jobID: "b", now: start)
        XCTAssertEqual(ledger.pendingCount(playlistID: playlist, now: start + 10), 2)
        ledger.arrived(playlistID: playlist, catalogID: "1")
        XCTAssertEqual(ledger.pendingCount(playlistID: playlist, now: start + 10), 1)
        XCTAssertEqual(
            ledger.pendingCount(playlistID: playlist, now: start + MusicCatalogAdd.InFlight.lifetime + 1),
            0
        )

        let edits = MusicCatalogAdd.PlaylistEdits()
        await edits.edited(playlist, at: start)
        let recent = await edits.recentEdit(playlist, now: start + 60)
        XCTAssertEqual(recent, start)
        let settled = await edits.recentEdit(playlist, now: start + MusicCatalogAdd.PlaylistEdits.settle + 1)
        XCTAssertNil(settled)
        await edits.edited(playlist, at: Date())
        await edits.synced(playlist)
        let afterSync = await edits.recentEdit(playlist)
        XCTAssertNil(afterSync)
    }

    func testASongStillOnItsWayIsNotSentAgain() {
        var ledger = MusicCatalogAdd.InFlight()
        let start = Date()
        let (playlist, song) = ("0123456789ABCDEF", "1440636694")
        XCTAssertNil(ledger.pending(playlistID: playlist, catalogID: song, countNow: 0, now: start))

        ledger.sent(playlistID: playlist, catalogID: song, countBefore: 0, jobID: "abcd1234", now: start)
        // A retry before Music shows the song finds the first send.
        XCTAssertEqual(
            ledger.pending(playlistID: playlist, catalogID: song, countNow: 0, now: start + 30)?.jobID,
            "abcd1234"
        )
        // Another playlist, or another song, is sent as usual.
        XCTAssertNil(ledger.pending(playlistID: "FEDCBA9876543210", catalogID: song, countNow: 0, now: start + 30))
        XCTAssertNil(ledger.pending(playlistID: playlist, catalogID: "1", countNow: 0, now: start + 30))
        // Once the playlist has one more copy, the song arrived, and a new add is a real second copy.
        XCTAssertNil(ledger.pending(playlistID: playlist, catalogID: song, countNow: 1, now: start + 60))
        XCTAssertNil(ledger.pending(playlistID: playlist, catalogID: song, countNow: 0, now: start + 61))

        // A send that never shows up is retried after its lifetime.
        ledger.sent(playlistID: playlist, catalogID: song, countBefore: 1, jobID: "ef567890", now: start)
        XCTAssertNotNil(ledger.pending(playlistID: playlist, catalogID: song, countNow: 1, now: start + 599))
        XCTAssertNil(
            ledger.pending(
                playlistID: playlist,
                catalogID: song,
                countNow: 1,
                now: start + MusicCatalogAdd.InFlight.lifetime + 1
            )
        )

        // A song the job matched, possibly under an equivalent catalog ID, is forgotten at once.
        ledger.sent(playlistID: playlist, catalogID: song, countBefore: 0, jobID: "11112222", now: start)
        ledger.arrived(playlistID: playlist, catalogID: song)
        XCTAssertNil(ledger.pending(playlistID: playlist, catalogID: song, countNow: 0, now: start + 1))

        let value = MusicCatalogAdd.InFlight.value(
            catalogID: song,
            entry: .init(jobID: "abcd1234", countBefore: 0, sentAt: start)
        )
        XCTAssertEqual(value.objectValue?["status"], "pending")
        XCTAssertEqual(value.objectValue?["notSentAgain"], true)
        XCTAssertEqual(value.objectValue?["jobID"], "abcd1234")
    }

    /// A job's answer lists no song on its way, which used to end the replacement with an error.
    func testAReplacementWaitsForASongThatARunningJobAdds() throws {
        let job = MusicCatalogAdd.Job(
            id: "abcd1234",
            playlistID: "P",
            songs: [.init(catalogID: "111")],
            startedAt: Date()
        )
        let waiting = try MusicCatalogAdd.replacement("111", in: job.value())
        XCTAssertNil(waiting.song["trackID"])
        XCTAssertEqual(waiting.song["status"], "pending")
        XCTAssertEqual(waiting.jobID, "abcd1234")

        let added = try MusicCatalogAdd.replacement("111", in: ["catalog": [["catalogID": "111", "trackID": "T"]]])
        XCTAssertEqual(added.song["trackID"], "T")
        XCTAssertNil(added.jobID)

        XCTAssertThrowsError(
            try MusicCatalogAdd.replacement("111", in: ["catalog": [["catalogID": "111", "error": "No such song"]]])
        )
        XCTAssertThrowsError(try MusicCatalogAdd.replacement("111", in: ["added": []]))
    }

    /// The user's own playlist can be listed beside a shared copy with the same global ID or name.
    func testAnEditableCloudCopyIsPreferred() {
        func cloud(_ id: String, _ name: String, _ canEdit: Bool, _ global: String? = nil)
            -> MusicCloudLibrary.CloudPlaylist
        {
            .init(id: id, name: name, dateAdded: nil, canEdit: canEdit, globalID: global)
        }
        func local(_ global: String?) -> MusicLibrarySnapshot.Playlist {
            .init(id: "X", name: "Beats", kind: "user", parentID: nil, trackIDs: [], dateAdded: nil, globalID: global)
        }
        let shared = cloud("p.shared", "Beats", false, "pl.u-x")
        let own = cloud("p.own", "Beats", true, "pl.u-x")
        XCTAssertEqual(MusicCloudLibrary.match(local("pl.u-x"), in: [shared, own])?.id, "p.own")
        XCTAssertEqual(MusicCloudLibrary.match(local(nil), in: [shared, own])?.id, "p.own")
        XCTAssertEqual(MusicCloudLibrary.match(local("pl.u-x"), in: [shared])?.id, "p.shared")
    }

    func testFoldersAreCreatedAndMatchedInTheCloud() throws {
        let body = try JSONSerialization.jsonObject(
            with: MusicCloudLibrary.creationBody(name: "Mix", description: "D", parent: "p.folder")
        )
        let expected: [String: Any] = [
            "attributes": ["name": "Mix", "description": "D"],
            "relationships": ["parent": ["data": [["id": "p.folder", "type": "library-playlist-folders"]]]],
        ]
        XCTAssertEqual(body as? NSDictionary, expected as NSDictionary)
        let top = try JSONSerialization.jsonObject(with: MusicCloudLibrary.creationBody(name: "Mix", parent: nil))
        XCTAssertEqual(top as? NSDictionary, ["attributes": ["name": "Mix"]] as NSDictionary)

        let page = Data(
            """
            {"data":[{"id":"p.1","type":"library-playlist-folders","attributes":{"name":"For Kaya","dateAdded":"2026-12-16T15:23:36Z"}},
            {"id":"p.2","type":"library-playlist-folders","attributes":{"name":"For Kaya","dateAdded":"2025-01-01T00:00:00Z"}},
            {"id":"p.3","type":"library-playlists","attributes":{"name":"For Kaya"}}]}
            """.utf8
        )
        let folders = MusicCloudLibrary.parseFolders(page)
        XCTAssertEqual(folders.map(\.id), ["p.1", "p.2"])
        let local = MusicLibrarySnapshot.Playlist(
            id: "X",
            name: "For Kaya",
            kind: "folder",
            parentID: nil,
            trackIDs: [],
            dateAdded: ISO8601DateFormatter().date(from: "2026-12-16T15:24:00Z"),
            globalID: nil
        )
        XCTAssertEqual(MusicCloudLibrary.match(local, in: folders)?.id, "p.1")

        // Beside a folder of the same name, one that Apple Music doesn't have must not pass for the other.
        let other = [folders[1]]
        XCTAssertEqual(MusicCloudLibrary.match(local, in: other)?.id, "p.2")
        XCTAssertNil(MusicCloudLibrary.match(local, in: other, sharesName: true))
    }

    /// Music loses the first change it sends to iCloud over a connection that died while idle.
    func testAnEditAfterAPauseWakesICloudFirst() async {
        let edits = MusicCloudEdits()
        let start = ContinuousClock.now
        let first = await edits.mayHaveLostConnection(now: start)
        XCTAssertTrue(first)
        await edits.edited(at: start)
        let soon = await edits.mayHaveLostConnection(now: start + .seconds(30))
        XCTAssertFalse(soon)
        let later = await edits.mayHaveLostConnection(now: start + .seconds(120))
        XCTAssertTrue(later)

        XCTAssertEqual(
            MusicPlaylistScripts.wakeTarget(of: MusicPlaylistScripts.moveIntoFolder(playlistID: "A", folderID: "B")),
            "A"
        )
        XCTAssertNil(MusicPlaylistScripts.wakeTarget(of: MusicPlaylistScripts.trackIDs(playlistID: "A")))
        XCTAssertNil(
            MusicPlaylistScripts.wakeTarget(of: MusicPlaylistScripts.createPlaylist(name: "A", description: ""))
        )
    }

    /// A song the playlist has, which Music didn't add again, is reported instead of staying pending.
    func testASongAlreadyInThePlaylistIsNotPending() throws {
        var song = MusicCatalogAdd.Song(catalogID: "111")
        song.alreadyInPlaylist = true
        XCTAssertFalse(song.isAwaited)
        XCTAssertEqual(song.value(finished: true).objectValue?["status"], "alreadyInPlaylist")
        let job = MusicCatalogAdd.Job(id: "abcd1234", playlistID: "P", songs: [song], startedAt: Date()).value()
        XCTAssertEqual(job.objectValue?["pending"], 0)
        XCTAssertEqual(job.objectValue?["alreadyInPlaylist"], 1)
        XCTAssertThrowsError(try MusicCatalogAdd.replacement("111", in: job))
    }

    func testAReplacementMovesOnlyWhenItsSongIsTheOneNewEntry() {
        let before = ["A", "B", "C"]
        XCTAssertTrue(MusicService.newEntryArrived(before: before, after: ["A", "B", "C", "N"]))
        XCTAssertFalse(MusicService.newEntryArrived(before: before, after: before))
        XCTAssertFalse(MusicService.newEntryArrived(before: before, after: ["A", "B", "C", "N", "M"]))
        XCTAssertFalse(MusicService.newEntryArrived(before: before, after: ["A", "C", "B", "N"]))
    }

    func testAJobReportsItsCountsAndOnlyTheSongsStillOutstanding() async throws {
        let jobs = MusicCatalogAdd.Jobs()
        let job = await jobs.start(
            playlistID: "0123456789ABCDEF",
            songs: ["1", "2", "3"].map { MusicCatalogAdd.Song(catalogID: $0) }
        )
        await jobs.update(job.id) { job in
            job.songs[0].trackID = "T1"
            job.songs[0].addedToPlaylist = true
            job.songs[1].error = "No song in the Apple Music catalog has this ID."
        }
        let found = await jobs.job(job.id.uppercased())
        let running = try XCTUnwrap(found?.value().objectValue)
        XCTAssertEqual(running["status"], "running")
        XCTAssertEqual(running["total"], 3)
        XCTAssertEqual(running["addedToPlaylist"], 1)
        XCTAssertEqual(running["failed"], 1)
        XCTAssertEqual(running["pending"], 1)
        // While it runs only the failed song is listed; at the end the one Music never showed is too.
        XCTAssertEqual(running["catalog"]?.arrayValue?.count, 1)
        await jobs.update(job.id) { $0.isFinished = true }
        let done = await jobs.job(job.id)
        XCTAssertEqual(done?.value().objectValue?["status"], "finished")
        XCTAssertEqual(done?.value().objectValue?["catalog"]?.arrayValue?.count, 2)
        let missing = await jobs.job("nope")
        XCTAssertNil(missing)
    }

    // MARK: - Review fixes in mattt/iMCP#440

    /// Music can show another new track while the song is on its way; it must not take the old track's place.
    func testAReplacementRefusesATrackMatchedOnlyByItsPlace() throws {
        for shown in ["999", nil] {
            var songs = [MusicCatalogAdd.Song(catalogID: "111")]
            MusicCatalogAdd.assign(&songs, entries: ["T"], catalogID: { _ in shown }, final: true)
            XCTAssertEqual(songs[0].trackID, "T")
            let answer: Value = ["catalog": [songs[0].value(finished: true)]]
            XCTAssertThrowsError(try MusicCatalogAdd.replacement("111", in: answer))
        }
        var songs = [MusicCatalogAdd.Song(catalogID: "111")]
        MusicCatalogAdd.assign(&songs, entries: ["T"], catalogID: { _ in "111" }, final: true)
        let exact = try MusicCatalogAdd.replacement("111", in: ["catalog": [songs[0].value(finished: true)]])
        XCTAssertEqual(exact.song["trackID"], "T")
    }

    func testTurningWritesOffStopsTheRequestsNotYetSent() async {
        let ids = (0 ..< 60).map(String.init)
        var asked = 0
        var sent: [String] = []
        do {
            try await MusicCloudLibrary.inRequests(ids) { _ in
                asked += 1
                if asked == 2 { throw MusicPlaylistWriteError.writesTurnedOff }
            } send: {
                sent += $0
            }
            XCTFail("The stop must reach the caller.")
        } catch {
            XCTAssertEqual(error as? MusicPlaylistWriteError, .writesTurnedOff)
        }
        XCTAssertEqual(sent, Array(ids.prefix(25)))
    }

    func testOnlyReadingScriptsRunWithoutTheWriteSwitch() {
        XCTAssertFalse(MusicPlaylistScripts.changesMusic(MusicPlaylistScripts.trackIDs(playlistID: "A")))
        XCTAssertFalse(MusicPlaylistScripts.changesMusic(MusicPlaylistScripts.trackTitles(playlistID: "A")))
        XCTAssertTrue(MusicPlaylistScripts.changesMusic(MusicPlaylistScripts.createPlaylist(name: "A")))
        XCTAssertTrue(
            MusicPlaylistScripts.changesMusic(MusicPlaylistScripts.removeTracks(playlistID: "A", trackIDs: []))
        )
    }

    /// A rebuild that has to be taken back deletes its own copies and leaves a song another device added.
    func testARebuildTakesBackOnlyItsOwnCopies() throws {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") != nil else {
            throw XCTSkip("Music isn't installed")
        }
        func positions(_ current: [String], copied: [String]) throws -> [String] {
            let script = try XCTUnwrap(NSAppleScript(source: MusicPlaylistScripts.source))
            let call = NSAppleScript.Subroutine(
                "copiedpositions",
                [.strings(current), .string("3"), .strings(copied)]
            )
            var errorInfo: NSDictionary?
            let answer = script.executeAppleEvent(call.event(), error: &errorInfo)
            XCTAssertNil(errorInfo)
            return MusicPlaylistResults.strings(ofList: answer)
        }
        XCTAssertEqual(try positions(["A", "B", "C", "C", "NEW", "B"], copied: ["C", "B"]), ["6", "4"])
        // One copy wasn't made: the song that arrived makes the count right, but stays.
        XCTAssertEqual(try positions(["A", "B", "C", "C", "NEW"], copied: ["C", "B"]), ["4"])
        // The original tracks are never among them.
        XCTAssertEqual(try positions(["A", "B", "C"], copied: ["C", "B"]), [])
    }

    func testANewPlaylistIsToldFromOthersOfItsName() {
        func playlist(_ id: String, in folder: String?, _ name: String = "Mix") -> MusicLibrarySnapshot.Playlist {
            .init(id: id, name: name, kind: "user", parentID: folder, trackIDs: [])
        }
        func find(_ folderID: String?, unseen: [String?] = [], _ playlists: MusicLibrarySnapshot.Playlist...)
            -> String?
        {
            MusicNewItems.find(
                kind: "user",
                name: "Mix",
                folderID: folderID,
                before: ["OLD"],
                unseenFolders: unseen,
                in: playlists
            )
        }
        XCTAssertEqual(find("F", playlist("OLD", in: "F"), playlist("G1", in: "G"), playlist("F1", in: "F")), "F1")
        XCTAssertNil(find("F", playlist("G1", in: "G"), playlist("X", in: "F", "Other")))
        XCTAssertNil(find(nil, playlist("G1", in: "G")))
        // Music can show it at the top level first, but not when an earlier one could be the one that turned up.
        XCTAssertEqual(find("F", playlist("T", in: nil)), "T")
        XCTAssertNil(find("F", unseen: ["G"], playlist("T", in: nil)))
        XCTAssertEqual(find("F", unseen: ["G"], playlist("F1", in: "F")), "F1")
        XCTAssertNil(find("F", unseen: ["F"], playlist("F1", in: "F")))
        XCTAssertNil(find("F", playlist("F1", in: "F"), playlist("F2", in: "F")))
    }

    func testCreationsWithOneNameRunOneAtATime() async throws {
        actor Log {
            private(set) var active = 0
            private(set) var most = 0
            func enter() {
                active += 1
                most = max(most, active)
            }
            func leave() { active -= 1 }
        }
        let (items, log) = (MusicNewItems(), Log())
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 4 {
                group.addTask {
                    _ = try? await items.oneAtATime(kind: "user", name: "Mix") {
                        await log.enter()
                        try await Task.sleep(for: .milliseconds(20))
                        await log.leave()
                        // A creation that fails lets the next one run.
                        if index == 0 { throw MusicPlaylistWriteError.failed("no") }
                        return .null
                    }
                }
            }
            try await group.waitForAll()
        }
        let most = await log.most
        XCTAssertEqual(most, 1)

        let start = Date()
        await items.gaveUp(kind: "user", name: "Mix", folderID: "F", at: start)
        let soon = await items.unseenFolders(kind: "user", name: "Mix", now: start + 60)
        XCTAssertEqual(soon, ["F"])
        let later = await items.unseenFolders(kind: "user", name: "Mix", now: start + MusicNewItems.lifetime + 1)
        XCTAssertEqual(later, [])
    }
}
