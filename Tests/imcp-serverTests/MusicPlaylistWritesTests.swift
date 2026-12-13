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
        XCTAssertEqual(MusicPlaylistWrites.toolNames, MusicService.shared.writeToolNames.subtracting(["music_control"]))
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

    /// Deleting a playlist and removing from the library each have one handler, and their tools refuse to
    /// run without confirm: true before anything reaches Music.
    func testDeletesHaveTheirOwnHandlersAndNeedConfirmation() async {
        let source = MusicPlaylistScripts.source
        XCTAssertEqual(source.components(separatedBy: "delete thePlaylist").count - 1, 1)
        XCTAssertEqual(source.components(separatedBy: "of library playlist 1 whose persistent ID").count - 1, 2)
        let deletesLibrary = source.components(separatedBy: "on removefromlibrary")[1]
            .components(separatedBy: "end removefromlibrary")[0]
        XCTAssertTrue(deletesLibrary.contains("delete (item 1 of matchingTracks)"))
        // Only removefromlibrary deletes a track found in the library playlist.
        XCTAssertEqual(source.components(separatedBy: "delete (item 1 of matchingTracks)").count - 1, 1)

        let tools = MusicService.shared.tools
        for (name, arguments) in [
            ("music_library_remove", ["trackIDs": Value.array(["0123456789ABCDEF"])]),
            ("music_library_remove", ["trackIDs": .array(["0123456789ABCDEF"]), "confirm": "true"]),
        ] {
            do {
                _ = try await tools.first { $0.name == name }!.callAsFunction(arguments)
                XCTFail("\(name) ran without confirm: true")
            } catch {
                XCTAssertTrue("\(error)".contains("confirm"), "\(error)")
            }
        }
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
        XCTAssertEqual(
            try MusicPlaylistResults.created(from: list([text("ID"), text("Mix")])),
            ["id": "ID", "name": "Mix", "trackCount": 0]
        )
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
                duration: nil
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
            MusicPlaylistScripts.rebuild(playlistID: "A", fromPosition: 2, positions: [5, 3, 4]).parameters,
            [.string("A"), .string("2"), .strings(["5", "3", "4"])]
        )
        // Highest first, so each delete leaves the rest where they were.
        XCTAssertEqual(
            MusicPlaylistScripts.deletePositions(playlistID: "A", positions: [2, 9, 4]).parameters,
            [.string("A"), .strings(["9", "4", "2"])]
        )
    }

    /// A removal by date takes only songs some playlist holds unless asked otherwise, and the dry run and the
    /// removal choose the same songs.
    func testLibraryRemovalSelection() throws {
        func track(_ id: String, day: Double, inLibrary: Bool = true) -> MusicLibrarySnapshot.Track {
            .init(
                id: id,
                name: id,
                artist: "",
                album: "",
                genre: "",
                dateAdded: Date(timeIntervalSince1970: day * 86400),
                catalogID: nil,
                contentRating: nil,
                inLibrary: inLibrary,
                duration: nil
            )
        }
        let tracks = [
            "A": track("A", day: 10), "B": track("B", day: 11), "C": track("C", day: 12),
            "D": track("D", day: 12, inLibrary: false),
        ]
        let snapshot = MusicLibrarySnapshot(
            tracks: tracks,
            playlists: [
                .init(
                    id: "P",
                    name: "Station",
                    kind: "user",
                    parentID: nil,
                    trackIDs: ["B", "D"],
                    dateAdded: nil,
                    globalID: nil
                ),
                .init(
                    id: "S",
                    name: "All Music",
                    kind: "smart",
                    parentID: nil,
                    trackIDs: ["A", "C"],
                    dateAdded: nil,
                    globalID: nil
                ),
            ]
        )
        let since = Date(timeIntervalSince1970: 10.5 * 86400)
        let byDate = MusicLibraryRemoval.plan(
            try .init(trackIDs: nil, addedAfter: since, addedBefore: nil, onlyInPlaylists: nil),
            in: snapshot
        )
        XCTAssertEqual(byDate.remove.map(\.id), ["B"])
        // C is only in a smart playlist, so it counts as the user's own add and stays.
        XCTAssertEqual(byDate.keptOnNoPlaylist.map(\.id), ["C"])
        let everything = MusicLibraryRemoval.plan(
            try .init(trackIDs: nil, addedAfter: since, addedBefore: nil, onlyInPlaylists: false),
            in: snapshot
        )
        XCTAssertEqual(everything.remove.map(\.id), ["C", "B"])
        let byID = MusicLibraryRemoval.plan(
            try .init(trackIDs: ["A", "D", "Z"], addedAfter: nil, addedBefore: nil, onlyInPlaylists: nil),
            in: snapshot
        )
        XCTAssertEqual(byID.remove.map(\.id), ["A"])
        XCTAssertEqual(byID.notInLibrary, ["D", "Z"])
        XCTAssertThrowsError(
            try MusicLibraryRemoval.Selection(trackIDs: nil, addedAfter: nil, addedBefore: nil, onlyInPlaylists: nil)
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

    func testACatalogSongMusicAlreadyHasIsAddedAsThatTrack() {
        func track(_ id: String, _ catalogID: String?, inLibrary: Bool) -> MusicLibrarySnapshot.Track {
            .init(
                id: id,
                name: "",
                artist: "",
                album: "",
                genre: "",
                dateAdded: nil,
                catalogID: catalogID,
                contentRating: nil,
                inLibrary: inLibrary,
                duration: nil
            )
        }
        let tracks = Dictionary(
            uniqueKeysWithValues: [
                track("0000000000000002", "299545317", inLibrary: false),
                track("0000000000000003", "299545317", inLibrary: true),
                track("0000000000000001", "89343444", inLibrary: false),
                track("0000000000000004", "89343444", inLibrary: false),
                track("0000000000000005", nil, inLibrary: true),
            ].map { ($0.id, $0) }
        )
        let found = MusicCatalogAdd.existingTracks(for: ["299545317", "89343444", "1"], in: tracks)
        // A library copy wins over a playlist-only one, then the lowest ID.
        XCTAssertEqual(found["299545317"], "0000000000000003")
        XCTAssertEqual(found["89343444"], "0000000000000001")
        // A song Music doesn't have is left to Apple Music.
        XCTAssertNil(found["1"])
        XCTAssertEqual(found.count, 2)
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
}
