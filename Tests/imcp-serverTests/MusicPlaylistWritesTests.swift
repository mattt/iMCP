import Foundation
import XCTest

/// These tests run whole calls against a pretend library and Apple Music.
final class MusicPlaylistWritesTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var world: World!

    override func setUp() {
        super.setUp()
        suiteName = "MusicPlaylistWritesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        world = World()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Creating a playlist

    func testARepeatedCreateNeverMakesASecondPlaylist() async throws {
        let first = try await client().create(name: "Road trip", description: "Songs")
        XCTAssertEqual(first["status"], "pending")

        // Music still doesn't show it, and iMCP was restarted, so only the stored record remembers it.
        let second = try await client().create(name: "Road trip", description: "Songs")
        XCTAssertEqual(second["status"], "pending")

        world.playlists.append(playlist("00000000000000AA", "Road trip"))
        let third = try await client().create(name: "Road trip", description: "Songs")
        XCTAssertEqual(third["id"], "00000000000000AA")
        XCTAssertEqual(third["alreadyCreated"], true)
        XCTAssertEqual(world.posts.count, 1)
    }

    func testACreateThatMayHaveWorkedIsNotSentAgain() async throws {
        world.postErrors = [URLError(.timedOut)]
        let first = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(first["status"], "pending")
        _ = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(world.posts.count, 1)
    }

    func testACreateThatWasNotSentCanBeMadeAgain() async throws {
        world.postErrors = [URLError(.notConnectedToInternet)]
        do {
            _ = try await client().create(name: "Road trip", description: nil)
            XCTFail("The call must say that no playlist was created.")
        } catch {}
        _ = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(world.posts.count, 2)
    }

    func testAnOlderPlaylistWithTheSameNameIsNotTheNewOne() async throws {
        world.playlists = [playlist("00000000000000AA", "Road trip")]
        let result = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(result["status"], "pending")
        XCTAssertNil(result["id"])
    }

    func testADeletedPlaylistCanBeMadeAgain() async throws {
        world.onPost = { $0.playlists = [playlist("00000000000000AA", "Road trip")] }
        let first = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(first["status"], "created")
        world.playlists = []
        world.onPost = { $0.playlists = [playlist("00000000000000BB", "Road trip")] }
        let second = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(second["id"], "00000000000000BB")
        XCTAssertEqual(second["alreadyCreated"], false)
    }

    func testARepeatedCreateReturnsTheFirstPlaylistBesideANewerOne() async throws {
        world.onPost = { $0.playlists = [playlist("00000000000000AA", "Road trip")] }
        _ = try await client().create(name: "Road trip", description: nil)
        world.playlists.append(playlist("00000000000000BB", "Road trip"))
        let second = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(second["id"], "00000000000000AA")
        XCTAssertEqual(second["alreadyCreated"], true)
    }

    func testAConfirmedPlaylistThatMusicShowsLateIsNotMadeAgain() async throws {
        let creations = MusicPlaylistCreations(defaults: defaults)
        let record = MusicPlaylistCreations.Record(
            name: "Road trip",
            startedAt: Date(timeIntervalSinceNow: -700),
            earlierIDs: [],
            cloudID: "p.new"
        )
        _ = await creations.begin(record)
        world.cloudNames["p.new"] = "Road trip"
        let second = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(second["status"], "pending")
        XCTAssertEqual(world.posts.count, 0)

        // It was renamed since, so the name is free again.
        world.cloudNames["p.new"] = "Holiday"
        _ = try await client().create(name: "Road trip", description: nil)
        XCTAssertEqual(world.posts.count, 1)
    }

    // MARK: - Adding songs

    func testTurningWritesOffDuringTheLastWaitStopsTheRequest() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        // The first storefront request finds the catalog, and the second comes right before the change.
        world.onStorefront = { if $0.storefronts == 2 { $0.areWritesEnabled = false } }
        let answer = try await client().add(trackIDs: [], catalogIDs: ["1"], to: "00000000000000AA")
        XCTAssertEqual(answer.songs.map(\.status), [.notSent])
        XCTAssertEqual(world.posts.count, 0)
    }

    func testTwoCallsAtOnceSendASongOnce() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        let client = client()
        async let first = client.add(trackIDs: [], catalogIDs: ["1", "2"], to: "00000000000000AA")
        async let second = client.add(trackIDs: [], catalogIDs: ["2", "1", "3"], to: "00000000000000AA")
        _ = try await (first, second)
        XCTAssertEqual(world.sentSongs.sorted(), ["1", "2", "3"])
    }

    func testASongThatIsStillOnItsWayIsNotSentAgain() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        let client = client()
        let first = try await client.add(trackIDs: [], catalogIDs: ["1"], to: "00000000000000AA")
        XCTAssertEqual(first.songs.map(\.status), [.pending])
        _ = try await client.add(trackIDs: [], catalogIDs: ["1"], to: "00000000000000AA")
        XCTAssertEqual(world.sentSongs, ["1"])

        world.show("1", as: "00000000000000B1", in: "00000000000000AA")
        _ = try await client.add(trackIDs: [], catalogIDs: ["1"], to: "00000000000000AA")
        XCTAssertEqual(world.sentSongs, ["1", "1"])
    }

    func testSongsAfterAFailedRequestAreReportedAsNotSent() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        world.postErrors = [nil, URLError(.timedOut)]
        let ids = (1 ... 60).map(String.init)
        let client = client()
        let answer = try await client.add(trackIDs: [], catalogIDs: ids, to: "00000000000000AA")
        XCTAssertEqual(answer.songs[..<25].map(\.status), .init(repeating: .pending, count: 25))
        XCTAssertEqual(answer.songs[25 ..< 50].map(\.status), .init(repeating: .unconfirmed, count: 25))
        XCTAssertEqual(answer.songs[50...].map(\.status), .init(repeating: .notSent, count: 10))

        // Only the songs that never went out are sent the next time.
        world.posts = []
        let second = try await client.add(trackIDs: [], catalogIDs: ids, to: "00000000000000AA")
        XCTAssertEqual(world.sentSongs, Array(ids[50...]))
        XCTAssertEqual(second.songs[..<25].map(\.status), .init(repeating: .pending, count: 25))
        XCTAssertEqual(second.songs[25 ..< 50].map(\.status), .init(repeating: .unconfirmed, count: 25))
    }

    func testASongThatAnotherCallCouldNotSendIsReportedAsNotSent() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        var client = client()
        let world = world!
        let additions = client.additions
        _ = await additions.claim(["1"], playlistID: "00000000000000AA", counts: [:], readAt: Date())
        // The other call's request fails while this call waits for Music to show the songs.
        client.library = {
            if !world.posts.isEmpty { await additions.release(["1"], playlistID: "00000000000000AA") }
            return world.snapshot
        }
        let answer = try await client.add(trackIDs: [], catalogIDs: ["1", "2"], to: "00000000000000AA")
        XCTAssertEqual(answer.songs.map(\.status), [.notSent, .pending])
        XCTAssertEqual(world.sentSongs, ["2"])
    }

    func testAShownSongIsAddedAndALibraryOnlySongIsRefused() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        world.tracks = [track("00000000000000C1", catalogID: "1"), track("00000000000000C2", catalogID: nil)]
        world.onPost = { $0.show("1", as: "00000000000000B1", in: "00000000000000AA") }
        let answer = try await client().add(
            trackIDs: ["00000000000000C1", "00000000000000C2"],
            catalogIDs: [],
            to: "00000000000000AA"
        )
        XCTAssertEqual(answer.songs.map(\.status), [.added, .failed])
        XCTAssertEqual(answer.songs[0].playlistTrackID, "00000000000000B1")
        XCTAssertEqual(answer.trackCount, 1)
        XCTAssertEqual(world.sentSongs, ["1"])
    }

    func testARepeatedSongSaysThatItWasAddedOnce() async throws {
        world.playlists = [playlist("00000000000000AA", "Mix")]
        world.onPost = { $0.show("1", as: "00000000000000B1", in: "00000000000000AA") }
        let answer = try await client().add(trackIDs: [], catalogIDs: ["1", "1"], to: "00000000000000AA")
        XCTAssertEqual(world.sentSongs, ["1"])
        XCTAssertNil(answer.songs[0].note)
        XCTAssertNotNil(answer.songs[1].note)
    }

    func testAPlaylistInTheCloudIsMatchedByGlobalIDThenNameThenDate() throws {
        let cloud = try JSONDecoder().decode(
            MusicCloudPage.self,
            from: Data(
                """
                {"data": [
                    {"id": "p.shared", "type": "library-playlists", "attributes": {"name": "Mix", "canEdit": false}},
                    {"id": "p.old", "type": "library-playlists",
                     "attributes": {"name": "Mix", "canEdit": true, "dateAdded": "2026-01-01T10:00:00Z"}},
                    {"id": "p.new", "type": "library-playlists",
                     "attributes": {"name": "Mix", "canEdit": true, "dateAdded": "2026-03-01T10:00:00Z"}},
                    {"id": "p.global", "type": "library-playlists",
                     "attributes": {"name": "Renamed", "canEdit": true, "playParams": {"globalId": "pl.u-1"}}}
                ]}
                """.utf8
            )
        ).data
        var mix = playlist("00000000000000AA", "Mix")
        var library = MusicLibrarySnapshot(tracks: [:], playlists: [mix])
        XCTAssertEqual(library.match(mix, in: Array(cloud[...1]))?.id, "p.old")
        // Another playlist here has the name too, so the one that Apple Music lists may be either.
        var other = playlist("00000000000000BB", "Mix")
        other.dateAdded = ISO8601DateFormatter().date(from: "2026-01-01T10:01:00Z")
        library = MusicLibrarySnapshot(tracks: [:], playlists: [mix, other])
        XCTAssertNil(library.match(mix, in: Array(cloud[...1])))
        mix.dateAdded = ISO8601DateFormatter().date(from: "2026-03-01T10:01:00Z")
        XCTAssertEqual(library.match(mix, in: cloud)?.id, "p.new")
        mix.globalID = "pl.u-1"
        XCTAssertEqual(library.match(mix, in: cloud)?.id, "p.global")
    }

    func testPlaylistsWithOneNameAndCloseDatesAreNotGuessed() throws {
        func cloud(_ dates: [String: String]) throws -> [MusicCloudPage.Resource] {
            let data = dates.map {
                [
                    "id": $0, "type": "library-playlists",
                    "attributes": ["name": "Mix", "canEdit": true, "dateAdded": $1],
                ]
                    as [String: Any]
            }
            return try JSONDecoder().decode(
                MusicCloudPage.self,
                from: JSONSerialization.data(withJSONObject: ["data": data])
            ).data
        }
        var first = playlist("00000000000000AA", "Mix")
        var second = playlist("00000000000000BB", "Mix")
        first.dateAdded = ISO8601DateFormatter().date(from: "2026-03-01T10:00:00Z")
        second.dateAdded = ISO8601DateFormatter().date(from: "2026-03-01T10:05:00Z")
        var library = MusicLibrarySnapshot(tracks: [:], playlists: [first, second])
        // Apple Music lists only the first one so far.
        XCTAssertNil(library.match(second, in: try cloud(["p.first": "2026-03-01T10:00:00Z"])))

        second.dateAdded = first.dateAdded
        library = MusicLibrarySnapshot(tracks: [:], playlists: [first, second])
        let both = try cloud(["p.first": "2026-03-01T10:00:00Z", "p.second": "2026-03-01T10:00:00Z"])
        XCTAssertNil(library.match(second, in: both))
    }

    // MARK: - Helpers

    /// A client as a new launch of iMCP has it: the stored creations stay, and the additions start empty.
    private func client() -> MusicPlaylistClient {
        let world = world!
        return MusicPlaylistClient(
            library: { world.snapshot },
            request: { try await world.answer($0, $1) },
            areWritesEnabled: { world.areWritesEnabled },
            creations: MusicPlaylistCreations(defaults: defaults),
            additions: MusicPlaylistAdditions(),
            patience: .milliseconds(20),
            interval: .milliseconds(5)
        )
    }
}

private func playlist(_ id: String, _ name: String, trackIDs: [String] = []) -> MusicLibrarySnapshot.Playlist {
    .init(id: id, name: name, kind: "user", parentID: nil, trackIDs: trackIDs)
}

private func track(_ id: String, catalogID: String?) -> MusicLibrarySnapshot.Track {
    .init(
        id: id,
        name: "Song",
        artist: "Artist",
        album: "Album",
        genre: "Pop",
        dateAdded: nil,
        catalogID: catalogID,
        contentRating: nil,
        inLibrary: true,
        mediaKind: .song
    )
}

/// The pretend library on this Mac and Apple Music. A lock guards it, because calls run at the same time.
private final class World: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    var playlists: [MusicLibrarySnapshot.Playlist] = []
    var tracks: [MusicLibrarySnapshot.Track] = []
    var areWritesEnabled = true
    var storefronts = 0
    var posts: [Data] = []
    /// What each `POST` in turn throws. A `POST` after the last one succeeds.
    var postErrors: [(any Error)?] = []
    /// The names that Apple Music gives for single playlists, by their IDs there.
    var cloudNames: [String: String] = [:]
    var onStorefront: (World) -> Void = { _ in }
    var onPost: (World) -> Void = { _ in }

    var snapshot: MusicLibrarySnapshot {
        lock.withLock {
            MusicLibrarySnapshot(
                tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
                playlists: playlists
            )
        }
    }

    var sentSongs: [String] {
        struct Body: Decodable {
            struct Song: Decodable { var id: String }
            var data: [Song]
        }
        return posts.flatMap { try! JSONDecoder().decode(Body.self, from: $0).data.map(\.id) }
    }

    func show(_ catalogID: String, as trackID: String, in playlistID: String) {
        tracks.append(track(trackID, catalogID: catalogID))
        playlists = playlists.map {
            $0.id == playlistID ? playlist($0.id, $0.name, trackIDs: $0.trackIDs + [trackID]) : $0
        }
    }

    func answer(_ path: String, _ body: Data?) async throws -> Data {
        // Lets calls that run at the same time overlap here, as real requests do.
        try await Task.sleep(for: .milliseconds(2))
        return try lock.withLock {
            if let body {
                posts.append(body)
                if !postErrors.isEmpty, let error = postErrors.removeFirst() { throw error }
                onPost(self)
                return Data(#"{"data": [{"id": "p.new", "type": "library-playlists"}]}"#.utf8)
            }
            if path == "/v1/me/storefront" {
                storefronts += 1
                onStorefront(self)
                return Data(#"{"data": [{"id": "us", "type": "storefronts"}]}"#.utf8)
            }
            if path.hasPrefix("/v1/catalog/us/songs?ids=") {
                let songs = path.dropFirst("/v1/catalog/us/songs?ids=".count).split(separator: ",").map {
                    #"{"id": "\#($0)", "type": "songs", "attributes": {"name": "Song", "artistName": "Artist"}}"#
                }
                return Data(#"{"data": [\#(songs.joined(separator: ","))]}"#.utf8)
            }
            if let (id, name) = cloudNames.first(where: { path == "/v1/me/library/playlists/\($0.key)" }) {
                return Data(
                    #"{"data": [{"id": "\#(id)", "type": "library-playlists", "attributes": {"name": "\#(name)"}}]}"#
                        .utf8
                )
            }
            let cloud = path.hasPrefix("/v1/me/library/playlists") ? playlists : []
            return try JSONSerialization.data(withJSONObject: [
                "data": cloud.map {
                    [
                        "id": "p.\($0.id)", "type": "library-playlists",
                        "attributes": ["name": $0.name, "canEdit": true],
                    ] as [String: Any]
                }
            ])
        }
    }
}
