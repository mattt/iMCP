import Foundation
import MusicKit
import XCTest

final class MusicTests: XCTestCase {
    private typealias SearchType = MusicService.CatalogSearchType

    /// The detail of Apple Music's answer can repeat the search term, so only the status and code are given.
    func testACatalogErrorSaysWhatAppleMusicAnswered() {
        for (status, expected) in [
            (400, "Apple Music refused the request (HTTP 400, code 40005)."),
            (403, "Apple Music refused the request (HTTP 403, code 40005)."),
            (429, "Apple Music got too many requests (HTTP 429, code 40005). Wait a minute and try again."),
            (503, "Apple Music failed (HTTP 503, code 40005). Try again later."),
        ] {
            let error = MusicService.catalogError(httpStatus: status, code: 40005)
            XCTAssertEqual(error.domain, "MusicServiceError")
            XCTAssertEqual(error.localizedDescription, expected)
        }
    }

    // MARK: - Search types

    func testAbsentOrNullTypesSelectTheDefaultSearch() throws {
        XCTAssertNil(try MusicService.requestedSearchTypes(from: nil))
        XCTAssertNil(try MusicService.requestedSearchTypes(from: .null))

        let resolved = MusicService.resolveSearchTypes(from: nil)
        XCTAssertEqual(resolved.types, [.songs, .albums, .artists, .playlists])
        XCTAssertFalse(resolved.includeTopResults)
    }

    func testEmptyTypesArrayIsAnError() {
        XCTAssertThrowsError(try MusicService.requestedSearchTypes(from: .array([]))) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("must not be empty"),
                error.localizedDescription
            )
        }
    }

    func testUnknownOrMistypedTypesAreErrors() {
        XCTAssertThrowsError(try MusicService.requestedSearchTypes(from: .array(["podcasts"])))
        XCTAssertThrowsError(try MusicService.requestedSearchTypes(from: .array([.int(1)])))
        XCTAssertThrowsError(try MusicService.requestedSearchTypes(from: .string("songs")))
    }

    func testRequestedTypesKeepTheirOrder() throws {
        let requested = try MusicService.requestedSearchTypes(
            from: .array(["stations", "songs", "songs"])
        )
        XCTAssertEqual(requested, [.stations, .songs, .songs])

        let resolved = MusicService.resolveSearchTypes(from: requested)
        XCTAssertEqual(resolved.types, [.stations, .songs])
        XCTAssertFalse(resolved.includeTopResults)
    }

    func testTopResultsIsAnOptionRatherThanAType() throws {
        let mixed = MusicService.resolveSearchTypes(from: [.albums, .topResults])
        XCTAssertEqual(mixed.types, [.albums])
        XCTAssertTrue(mixed.includeTopResults)

        let onlyTopResults = MusicService.resolveSearchTypes(from: [.topResults])
        XCTAssertEqual(onlyTopResults.types, SearchType.defaultTypes)
        XCTAssertTrue(onlyTopResults.includeTopResults)
        XCTAssertNil(SearchType.topResults.searchableType)
        XCTAssertTrue(
            SearchType.allCases.filter { $0 != .topResults }.allSatisfy { $0.searchableType != nil }
        )
    }

    // MARK: - Seek

    func testSeekRejectsNonFinitePositions() {
        for position in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try MusicService.seekPosition(position, duration: 200))
            XCTAssertThrowsError(try MusicService.seekPosition(position, duration: nil))
        }
    }

    func testSeekClampsToTheTrackDuration() throws {
        XCTAssertEqual(try MusicService.seekPosition(-5, duration: 200), 0)
        XCTAssertEqual(try MusicService.seekPosition(42.5, duration: 200), 42.5)
        XCTAssertEqual(try MusicService.seekPosition(500, duration: 200), 200)
        XCTAssertEqual(try MusicService.seekPosition(.greatestFiniteMagnitude, duration: 200), 200)
    }

    /// Compiling reads the Music dictionary but runs nothing.
    func testSeekReadsTheDurationAndSeeksInOneScript() throws {
        let script = try MusicService.seekScript(position: 90)
        XCTAssertTrue(script.contains("set targetPosition to 90.000"), script)
        XCTAssertTrue(script.contains("set trackDuration to duration of current track"), script)
        XCTAssertTrue(script.contains("set player position to targetPosition"), script)
        XCTAssertEqual(script.components(separatedBy: "tell application").count - 1, 1, script)

        XCTAssertTrue(try MusicService.seekScript(position: -5).contains("set targetPosition to 0.000"))
        XCTAssertTrue(
            try MusicService.seekScript(position: 1e12).contains(
                "set targetPosition to \(MusicService.appleScriptNumber(MusicService.maximumSeekPosition))"
            )
        )
        XCTAssertThrowsError(try MusicService.seekScript(position: .nan))

        var errorInfo: NSDictionary?
        XCTAssertTrue(
            try XCTUnwrap(NSAppleScript(source: script)).compileAndReturnError(&errorInfo),
            String(describing: errorInfo)
        )
    }

    func testSeekClampsToTheMaximumWithoutAUsableDuration() throws {
        let maximum = MusicService.maximumSeekPosition
        XCTAssertEqual(try MusicService.seekPosition(1e300, duration: nil), maximum)
        XCTAssertEqual(try MusicService.seekPosition(1e300, duration: 0), maximum)
        XCTAssertEqual(try MusicService.seekPosition(1e300, duration: .infinity), maximum)
        XCTAssertEqual(try MusicService.seekPosition(1e300, duration: .nan), maximum)
        XCTAssertEqual(try MusicService.seekPosition(1e300, duration: maximum * 2), maximum)
        XCTAssertEqual(try MusicService.seekPosition(60, duration: nil), 60)
    }

    func testAppleScriptNumbersUsePlainDecimalNotation() throws {
        XCTAssertEqual(MusicService.appleScriptNumber(0), "0.000")
        XCTAssertEqual(MusicService.appleScriptNumber(-0.0), "0.000")
        XCTAssertEqual(MusicService.appleScriptNumber(90), "90.000")
        XCTAssertEqual(MusicService.appleScriptNumber(12.3456), "12.346")
        XCTAssertEqual(MusicService.appleScriptNumber(1e-7), "0.000")
        XCTAssertEqual(
            MusicService.appleScriptNumber(MusicService.maximumSeekPosition),
            "86400.000"
        )

        let clamped = try MusicService.seekPosition(1e300, duration: nil)
        let text = MusicService.appleScriptNumber(clamped)
        XCTAssertFalse(text.contains("e"), text)
        XCTAssertFalse(text.contains(","), text)
    }

    // MARK: - Integer arguments

    func testExactIntAcceptsIntegersAndWholeDoubles() {
        XCTAssertEqual(MusicService.exactInt(from: .int(25)), 25)
        XCTAssertEqual(MusicService.exactInt(from: .double(25)), 25)
        XCTAssertEqual(MusicService.exactInt(from: .double(-3)), -3)
    }

    func testExactIntRejectsFractionsOutOfRangeValuesAndOtherTypes() {
        XCTAssertNil(MusicService.exactInt(from: .double(2.5)))
        XCTAssertNil(MusicService.exactInt(from: .double(1e300)))
        XCTAssertNil(MusicService.exactInt(from: .double(.nan)))
        XCTAssertNil(MusicService.exactInt(from: .double(.infinity)))
        XCTAssertNil(MusicService.exactInt(from: .string("10")))
        XCTAssertNil(MusicService.exactInt(from: .bool(true)))
        XCTAssertNil(MusicService.exactInt(from: .null))
    }

    // MARK: - Playlists

    func testPlaylistIDsMustBePersistentIDs() throws {
        XCTAssertEqual(
            try MusicService.playlistID(from: .string("A0B8C1E7B52DD217")),
            "A0B8C1E7B52DD217"
        )
        XCTAssertEqual(
            try MusicService.playlistID(from: .string("a0b8c1e7b52dd217")),
            "A0B8C1E7B52DD217"
        )

        for value: Value? in [
            nil, .null, .string(""), .string("A0B8C1E7B52DD21"), .string("A0B8C1E7B52DD2170"),
            .string("G0B8C1E7B52DD217"), .string("\" & quit & \""), .int(1),
        ] {
            XCTAssertThrowsError(try MusicService.playlistID(from: value), String(describing: value))
        }
    }

    func testPlaylistTrackPageDefaultsAndBounds() throws {
        let defaults = try MusicService.playlistTrackPage(from: [:])
        XCTAssertEqual(defaults.offset, 0)
        XCTAssertEqual(defaults.limit, 100)

        let page = try MusicService.playlistTrackPage(from: ["offset": .int(200), "limit": .double(500)])
        XCTAssertEqual(page.offset, 200)
        XCTAssertEqual(page.limit, 500)

        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["limit": .int(0)]))
        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["limit": .int(501)]))
        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["limit": .string("10")]))
        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["offset": .int(-1)]))
        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["offset": .double(1.5)]))
    }

    func testPlaylistTrackPageRejectsOffsetsThatWouldOverflow() throws {
        XCTAssertThrowsError(try MusicService.playlistTrackPage(from: ["offset": .int(Int.max)]))
        for limit in [1, 100, 500] {
            XCTAssertThrowsError(
                try MusicService.playlistTrackPage(from: [
                    "offset": .int(Int.max - limit + 1), "limit": .int(limit),
                ])
            )
            let page = try MusicService.playlistTrackPage(from: [
                "offset": .int(Int.max - limit), "limit": .int(limit),
            ])
            XCTAssertNil(
                MusicService.nextPlaylistTrackOffset(
                    offset: page.offset,
                    limit: page.limit,
                    total: Int.max
                )
            )
            XCTAssertTrue(
                MusicService.playlistTracksScript(
                    id: "A0B8C1E7B52DD217",
                    offset: page.offset,
                    limit: page.limit
                ).contains("set lastIndex to \(Int.max)")
            )
        }
    }

    func testNextPlaylistTrackOffsetStopsAtTheEnd() {
        XCTAssertEqual(MusicService.nextPlaylistTrackOffset(offset: 0, limit: 100, total: 607), 100)
        XCTAssertEqual(MusicService.nextPlaylistTrackOffset(offset: 500, limit: 100, total: 607), 600)
        XCTAssertNil(MusicService.nextPlaylistTrackOffset(offset: 600, limit: 100, total: 607))
        XCTAssertNil(MusicService.nextPlaylistTrackOffset(offset: 0, limit: 100, total: 100))
        XCTAssertNil(MusicService.nextPlaylistTrackOffset(offset: 700, limit: 100, total: 607))
        XCTAssertNil(MusicService.nextPlaylistTrackOffset(offset: 0, limit: 100, total: 0))
    }

    func testPlaylistTracksEncodeNextOffset() throws {
        for (offset, total) in [(600, 607), (0, 0), (700, 607), (0, 607)] {
            let nextOffset = MusicService.nextPlaylistTrackOffset(
                offset: offset,
                limit: 100,
                total: total
            )
            let response = MusicPlaylistTracks(
                id: "A0B8C1E7B52DD217",
                name: "Library",
                total: total,
                offset: offset,
                nextOffset: nextOffset,
                tracks: []
            )
            let data = try JSONEncoder().encode(response)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if let nextOffset {
                XCTAssertEqual(json["nextOffset"] as? Int, nextOffset)
            } else {
                XCTAssertTrue(json["nextOffset"] is NSNull)
            }
        }
    }

    /// Compiling reads the Music dictionary but runs nothing.
    func testPlaylistsScriptCompiles() throws {
        XCTAssertTrue(MusicService.playlistsScript.contains("every library playlist"))
        XCTAssertTrue(MusicService.playlistsScript.contains("every user playlist"))
        var errorInfo: NSDictionary?
        XCTAssertTrue(
            try XCTUnwrap(NSAppleScript(source: MusicService.playlistsScript))
                .compileAndReturnError(&errorInfo),
            String(describing: errorInfo)
        )
    }

    /// Compiling reads the Music dictionary but runs nothing.
    func testPlaylistTracksScriptReadsOnePageAndCompiles() throws {
        let script = MusicService.playlistTracksScript(id: "A0B8C1E7B52DD217", offset: 100, limit: 50)
        XCTAssertTrue(script.contains("persistent ID is \"A0B8C1E7B52DD217\""), script)
        XCTAssertTrue(script.contains("set firstIndex to 101"), script)
        XCTAssertTrue(script.contains("set lastIndex to 150"), script)
        XCTAssertEqual(script.components(separatedBy: "tell application").count - 1, 1, script)

        var errorInfo: NSDictionary?
        XCTAssertTrue(
            try XCTUnwrap(NSAppleScript(source: script)).compileAndReturnError(&errorInfo),
            String(describing: errorInfo)
        )
    }

    // MARK: - Library additions

    private typealias AddRequest = MusicService.LibraryAddRequest
    private typealias AddItem = MusicService.LibraryAddItem

    private func entry(_ id: String, _ type: String) -> Value {
        .object(["id": .string(id), "type": .string(type)])
    }

    func testLibraryAddItemsMustBeANonEmptyArrayOfAtMostFifty() {
        XCTAssertThrowsError(try MusicService.libraryAddRequests(from: nil))
        XCTAssertThrowsError(try MusicService.libraryAddRequests(from: .null))
        XCTAssertThrowsError(try MusicService.libraryAddRequests(from: .array([])))
        XCTAssertThrowsError(try MusicService.libraryAddRequests(from: entry("1", "album")))
        let tooMany = Value.array((0 ... 50).map { entry("\($0)", "song") })
        XCTAssertThrowsError(try MusicService.libraryAddRequests(from: tooMany)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Nothing was added"), error.localizedDescription)
        }
        let fifty = Value.array((0 ..< 50).map { entry("\($0)", "song") })
        XCTAssertEqual(try MusicService.libraryAddRequests(from: fifty).count, 50)
    }

    func testLibraryAddParsesEachTypeThatSearchReturns() throws {
        let requests = try MusicService.libraryAddRequests(
            from: .array([
                entry("1616728060", "album"),
                entry("1616728064", "song"),
                entry("pl.f4d106fed2bd41149aaacabb233eb5eb", "playlist"),
                entry("1445817410", "musicVideo"),
            ])
        )
        XCTAssertEqual(
            requests,
            [
                .item(AddItem(id: "1616728060", type: .album)),
                .item(AddItem(id: "1616728064", type: .song)),
                .item(AddItem(id: "pl.f4d106fed2bd41149aaacabb233eb5eb", type: .playlist)),
                .item(AddItem(id: "1445817410", type: .musicVideo)),
            ]
        )
    }

    func testABadEntryFailsAloneAndKeepsItsPlace() throws {
        let requests = try MusicService.libraryAddRequests(
            from: .array([
                entry("1", "album"),
                entry("2", "artist"),
                entry("3/../me", "song"),
                .string("4"),
                entry("5", "song"),
            ])
        )
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests[0], .item(AddItem(id: "1", type: .album)))
        XCTAssertEqual(requests[4], .item(AddItem(id: "5", type: .song)))

        for (index, request) in requests.enumerated() where (1 ... 3).contains(index) {
            guard case .invalid(let result) = request else {
                return XCTFail("Entry \(index) should be invalid: \(request)")
            }
            XCTAssertEqual(result.status, .failed)
            XCTAssertNotNil(result.error)
        }
        if case .invalid(let artist) = requests[1] {
            XCTAssertEqual(artist.id, "2")
            XCTAssertEqual(artist.type, "artist")
            XCTAssertTrue(artist.error?.contains("artists") == true, artist.error ?? "")
        }
    }

    func testABatchWithNoValidEntryReturnsTheirErrors() throws {
        let invalid = try MusicService.libraryAddRequests(from: .array([entry("1", "artist"), .string("2")]))
        let results = try XCTUnwrap(MusicService.resultsWithoutValidItems(invalid))
        XCTAssertEqual(results.map(\.status), [.failed, .failed])
        XCTAssertTrue(results[0].error?.contains("artists") == true, results[0].error ?? "")

        let mixed = try MusicService.libraryAddRequests(from: .array([entry("1", "artist"), entry("2", "album")]))
        XCTAssertNil(MusicService.resultsWithoutValidItems(mixed))
    }

    func testResultsShortenLongInvalidValues() throws {
        let longID = String(repeating: "9", count: 5000)
        let longType = String(repeating: "t", count: 5000)
        let requests = try MusicService.libraryAddRequests(
            from: .array([entry(longID, "album"), entry("1", longType)])
        )
        let results = try XCTUnwrap(MusicService.resultsWithoutValidItems(requests))
        XCTAssertEqual(results[0].id, String(repeating: "9", count: 100) + "…")
        XCTAssertEqual(results[1].type, String(repeating: "t", count: 100) + "…")
        XCTAssertEqual(MusicService.shortened(String(repeating: "1", count: 100)).count, 100)
    }

    func testRepeatedEntriesKeepTheirPlaces() throws {
        let requests = try MusicService.libraryAddRequests(
            from: .array([entry("1", "album"), entry("1", "song"), entry("1", "album")])
        )
        XCTAssertEqual(
            requests,
            [
                .item(AddItem(id: "1", type: .album)),
                .item(AddItem(id: "1", type: .song)),
                .item(AddItem(id: "1", type: .album)),
            ]
        )
    }

    func testCatalogIDsAreLimitedToURLSafeCharacters() {
        XCTAssertTrue(MusicService.isCatalogID("1616728060"))
        XCTAssertTrue(MusicService.isCatalogID("pl.u-AkAmPlyUxXxXxX"))
        XCTAssertFalse(MusicService.isCatalogID(""))
        XCTAssertFalse(MusicService.isCatalogID("1,2"))
        XCTAssertFalse(MusicService.isCatalogID("1&ids[songs]=2"))
        XCTAssertFalse(MusicService.isCatalogID("a/b"))
        XCTAssertFalse(MusicService.isCatalogID("١٢٣"))
        XCTAssertFalse(MusicService.isCatalogID(String(repeating: "1", count: 101)))
    }

    func testLibraryAddRequestsUseTheAppleMusicAPIResourceTypes() throws {
        let add = try XCTUnwrap(MusicService.libraryAddURL(for: AddItem(id: "1445817410", type: .musicVideo)))
        let components = try XCTUnwrap(URLComponents(url: add, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "api.music.apple.com")
        XCTAssertEqual(components.path, "/v1/me/library")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "ids[music-videos]", value: "1445817410")])

        let lookup = try XCTUnwrap(
            MusicService.catalogLookupURL(storefront: "us", type: .album, ids: ["1", "2"])
        )
        XCTAssertEqual(
            lookup.absoluteString,
            "https://api.music.apple.com/v1/catalog/us/albums?ids=1,2&relate=library"
        )
    }

    func testCatalogLookupReadsTitlesArtistsAndLibraryRelationships() throws {
        let json = """
            {"data": [
              {"id": "1", "type": "albums",
               "attributes": {"name": "In Library", "artistName": "Artist"},
               "relationships": {"library": {"data": [{"id": "l.abc", "type": "library-albums"}]}}},
              {"id": "2", "type": "albums",
               "attributes": {"name": "Not In Library", "artistName": "Artist"},
               "relationships": {"library": {"data": []}}},
              {"id": "pl.3", "type": "playlists",
               "attributes": {"name": "Playlist", "curatorName": "Curator"}}
            ]}
            """
        let entries = try MusicService.catalogLookupEntries(from: Data(json.utf8))
        XCTAssertEqual(
            entries,
            [
                "1": .init(title: "In Library", artistName: "Artist", isInLibrary: true),
                "2": .init(title: "Not In Library", artistName: "Artist", isInLibrary: false),
                "pl.3": .init(title: "Playlist", artistName: "Curator", isInLibrary: false),
            ]
        )
    }

    func testAccountsWithoutASubscriptionOrSyncLibraryGetAClearError() {
        XCTAssertNil(
            MusicService.libraryAddAccountError(canPlayCatalogContent: true, hasCloudLibraryEnabled: true)
        )
        let noSubscription = MusicService.libraryAddAccountError(
            canPlayCatalogContent: false,
            hasCloudLibraryEnabled: false
        )
        XCTAssertTrue(
            noSubscription?.localizedDescription.contains("Apple Music subscription") == true,
            noSubscription?.localizedDescription ?? ""
        )
        let noSync = MusicService.libraryAddAccountError(
            canPlayCatalogContent: true,
            hasCloudLibraryEnabled: false
        )
        XCTAssertTrue(
            noSync?.localizedDescription.contains("Sync Library") == true,
            noSync?.localizedDescription ?? ""
        )
    }

    func testRefusalsFailAndServerErrorsAreUnconfirmed() {
        let refused = MusicService.libraryAddOutcome(httpStatus: 403, title: "Forbidden", detail: "No subscription")
        XCTAssertEqual(refused.0, .failed)
        XCTAssertEqual(
            refused.error,
            "Apple Music refused to add the item (HTTP 403: Forbidden: No subscription). Nothing was added."
        )

        for status in [500, 502, 503, 504] {
            let outcome = MusicService.libraryAddOutcome(httpStatus: status)
            XCTAssertEqual(outcome.0, .unconfirmed, "\(status)")
            let message = outcome.error ?? ""
            XCTAssertTrue(message.contains("HTTP \(status)"), message)
            XCTAssertFalse(message.contains("Nothing was added"), message)
        }

        let redirect = MusicService.libraryAddOutcome(httpStatus: 301)
        XCTAssertEqual(redirect.0, .failed)
        XCTAssertTrue(redirect.error?.contains("HTTP 301") == true, redirect.error ?? "")
        XCTAssertTrue(redirect.error?.contains("Nothing was added") == true, redirect.error ?? "")
        for status in [300, 302, 304, 307, 308] {
            XCTAssertEqual(MusicService.libraryAddOutcome(httpStatus: status).0, .failed, "\(status)")
        }

        XCTAssertEqual(MusicService.libraryAddOutcome(httpStatus: 102).0, .unconfirmed)
        XCTAssertEqual(MusicService.libraryAddOutcome(httpStatus: 202).0, .added)
        XCTAssertNil(MusicService.libraryAddOutcome(httpStatus: 202).error)
    }

    /// `MusicDataRequest.Error` has no public initializer,
    /// so this checks the status rule that a thrown error goes through, with the fields it carries.
    func testAThrown503IsUnconfirmedWithItsTitleAndDetail() {
        let outcome = MusicService.libraryAddOutcome(
            httpStatus: 503,
            title: "Service Unavailable",
            detail: "Try again later"
        )
        XCTAssertEqual(outcome.0, .unconfirmed)
        XCTAssertEqual(
            outcome.error,
            "Couldn't confirm that this item was added: Apple Music answered HTTP 503: Service Unavailable: Try again later. It may or may not be in the library; calling again is safe."
        )
    }

    func testResultsOmitMissingFields() throws {
        let result = MusicLibraryAddResult(id: "1", type: "album", status: .alreadyInLibrary)
        let data = try JSONEncoder().encode(result)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "type", "status"])
        XCTAssertEqual(object["status"] as? String, "alreadyInLibrary")
    }

    // MARK: - Library add batches

    /// A stand-in for Apple Music and the write setting that records each add request.
    private final class FakeLibrary: @unchecked Sendable {
        private let lock = NSLock()
        private var _posted: [AddItem] = []
        private var _lookedUp: [[String]] = []
        private var _writesEnabled = true
        private let queue = LibraryAddQueue()

        /// Catalog entries by type and ID.
        /// A type that's missing here and from `lookupFailures` has every requested ID, with no title.
        var catalog: [MusicService.LibraryAddType: [String: MusicService.CatalogLookupEntry]] = [:]
        /// The error of each type whose lookup fails.
        var lookupFailures: [MusicService.LibraryAddType: any Error] = [:]
        /// The outcome of adding each ID; an ID that's missing answers 202.
        var outcomes: [String: Result<Int, any Error>] = [:]
        /// Runs after each add request, with the ID it sent.
        var afterAdd: (@Sendable (String) -> Void)?
        /// Runs before each add request, with the ID it sends.
        var beforeAdd: (@Sendable (String) async -> Void)?

        /// The IDs of the add requests, in order.
        var posted: [String] { postedItems.map(\.id) }
        /// The items of the add requests, in order.
        var postedItems: [AddItem] { lock.withLock { _posted } }
        /// The IDs of each lookup, in order.
        var lookedUp: [[String]] { lock.withLock { _lookedUp } }

        /// The number of calls that wait for another call to finish.
        var waitingCalls: Int {
            get async { await queue.waitingCount }
        }

        var writesEnabled: Bool {
            get { lock.withLock { _writesEnabled } }
            set { lock.withLock { _writesEnabled = newValue } }
        }

        var client: MusicService.LibraryAddClient {
            MusicService.LibraryAddClient(
                lookUp: { items in
                    self.lock.withLock { self._lookedUp.append(items.map(\.id)) }
                    let posted = Set(self.posted)
                    var lookups: [MusicService.LibraryAddType: MusicService.CatalogLookup] = [:]
                    for item in items {
                        if let error = self.lookupFailures[item.type] {
                            lookups[item.type] = .failure(error)
                        } else if let entries = self.catalog[item.type] {
                            lookups[item.type] = .success(
                                entries.mapValues { entry in
                                    var entry = entry
                                    entry.isInLibrary = entry.isInLibrary || posted.contains(item.id)
                                    return entry
                                }
                            )
                        } else {
                            var entries = (try? lookups[item.type]?.get()) ?? [:]
                            entries[item.id] = .init(
                                title: nil,
                                artistName: nil,
                                isInLibrary: posted.contains(item.id)
                            )
                            lookups[item.type] = .success(entries)
                        }
                    }
                    return lookups
                },
                add: { item in
                    await self.beforeAdd?(item.id)
                    self.lock.withLock { self._posted.append(item) }
                    defer { self.afterAdd?(item.id) }
                    return try (self.outcomes[item.id] ?? .success(202)).get()
                },
                areWritesEnabled: { self.writesEnabled },
                queue: queue
            )
        }
    }

    /// A gate that holds tasks until it opens.
    private actor Latch {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    private struct TimedOut: Error {}

    /// Waits until `condition` is true, or throws after about a second.
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0 ..< 1000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw TimedOut()
    }

    /// A holder for a task that a fake's closure cancels.
    private final class TaskHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var _task: Task<[MusicLibraryAddResult], any Error>?

        var task: Task<[MusicLibraryAddResult], any Error>? {
            get { lock.withLock { _task } }
            set { lock.withLock { _task = newValue } }
        }
    }

    /// Resumes a continuation once, with the first result that arrives.
    private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?

        init(_ continuation: CheckedContinuation<T, any Error>) {
            self.continuation = continuation
        }

        func resume(with result: Result<T, any Error>) {
            lock.withLock {
                defer { continuation = nil }
                return continuation
            }?.resume(with: result)
        }
    }

    /// Returns the value of `task`, or throws if it takes longer than about two seconds.
    /// A task that hangs is left behind, so the test fails instead of hanging.
    private func value<T: Sendable>(of task: Task<T, any Error>) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { once.resume(with: await task.result) }
            Task {
                try? await Task.sleep(for: .seconds(2))
                once.resume(with: .failure(TimedOut()))
            }
        }
    }

    private func album(_ title: String, inLibrary: Bool = false) -> MusicService.CatalogLookupEntry {
        .init(title: title, artistName: "Artist", isInLibrary: inLibrary)
    }

    private func addBatch(_ entries: [Value], to library: FakeLibrary) async throws -> [MusicLibraryAddResult] {
        let requests = try MusicService.libraryAddRequests(from: .array(entries))
        return await MusicService.addToLibrary(requests, using: library.client)
    }

    func testABatchReportsEachItemInOrder() async throws {
        let library = FakeLibrary()
        library.catalog = [.album: ["1": album("Owned", inLibrary: true), "2": album("New"), "4": album("Refused")]]
        library.outcomes["4"] = .failure(URLError(.notConnectedToInternet))

        let results = try await addBatch(
            [entry("1", "album"), entry("2", "album"), entry("3", "album"), entry("4", "album"), entry("5", "artist")],
            to: library
        )

        XCTAssertEqual(results.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(results.map(\.status), [.alreadyInLibrary, .added, .failed, .failed, .failed])
        XCTAssertEqual(results[1].title, "New")
        XCTAssertEqual(results[1].artistName, "Artist")
        XCTAssertTrue(results[2].error?.contains("No album has this ID") == true, results[2].error ?? "")
        XCTAssertEqual(library.posted, ["2", "4"])
    }

    func testItemsWhoseLookupFailedAreNotSent() async throws {
        let library = FakeLibrary()
        library.catalog = [.album: ["1": album("New")]]
        library.lookupFailures = [.song: URLError(.timedOut)]

        let results = try await addBatch([entry("2", "song"), entry("1", "album"), entry("3", "song")], to: library)

        XCTAssertEqual(library.posted, ["1"])
        XCTAssertEqual(results.map(\.status), [.failed, .added, .failed])
        let message = try XCTUnwrap(results[0].error)
        XCTAssertTrue(message.contains("lookup failed"), message)
        XCTAssertTrue(message.contains(URLError(.timedOut).localizedDescription), message)
        XCTAssertTrue(message.contains("Nothing was added"), message)
    }

    func testItemsWhoseLookupFailedAreNotSentAfterAStop() async throws {
        let library = FakeLibrary()
        library.lookupFailures = [.song: URLError(.timedOut)]
        library.writesEnabled = false

        let results = try await addBatch([entry("1", "song")], to: library)

        XCTAssertEqual(library.posted, [])
        XCTAssertEqual(results.map(\.status), [.notSent])
    }

    func testTurningWritesOffStopsTheRemainingAdds() async throws {
        let library = FakeLibrary()
        library.afterAdd = { _ in library.writesEnabled = false }

        let results = try await addBatch([entry("1", "album"), entry("2", "album"), entry("3", "song")], to: library)

        XCTAssertEqual(library.posted, ["1"])
        XCTAssertEqual(results.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(results.map(\.status), [.added, .notSent, .notSent])
        XCTAssertTrue(results[1].error?.contains("turned off") == true, results[1].error ?? "")
    }

    func testCancellingStopsTheRemainingAdds() async throws {
        let library = FakeLibrary()
        library.afterAdd = { _ in withUnsafeCurrentTask { $0?.cancel() } }

        let results = try await addBatch([entry("1", "album"), entry("2", "album")], to: library)

        XCTAssertEqual(library.posted, ["1"])
        XCTAssertEqual(results.map(\.status), [.added, .notSent])
        XCTAssertTrue(results[1].error?.contains("cancelled") == true, results[1].error ?? "")
    }

    func testItemsAlreadyInTheLibraryAreReportedAfterAStop() async throws {
        let library = FakeLibrary()
        library.catalog = [.album: ["1": album("New"), "2": album("Owned", inLibrary: true), "3": album("Next")]]
        library.afterAdd = { _ in library.writesEnabled = false }

        let results = try await addBatch([entry("1", "album"), entry("2", "album"), entry("3", "album")], to: library)

        XCTAssertEqual(results.map(\.status), [.added, .alreadyInLibrary, .notSent])
        XCTAssertEqual(results[2].title, "Next")
    }

    func testRepeatedItemsGetAResultEachAndOneRequest() async throws {
        let library = FakeLibrary()
        library.catalog = [.album: ["A": album("Album A"), "B": album("Album B")]]

        let results = try await addBatch([entry("A", "album"), entry("A", "album"), entry("B", "album")], to: library)

        XCTAssertEqual(library.posted, ["A", "B"])
        XCTAssertEqual(results.map(\.id), ["A", "A", "B"])
        XCTAssertEqual(results.map(\.title), ["Album A", "Album A", "Album B"])
        XCTAssertEqual(results.map(\.status), [.added, .added, .added])
    }

    func testAnItemOfAnotherTypeWithTheSameIDIsADistinctItem() async throws {
        let library = FakeLibrary()
        library.catalog = [
            .album: ["A": album("Album A")],
            .song: ["A": .init(title: "Song A", artistName: "Artist", isInLibrary: false)],
        ]
        library.outcomes = ["A": .success(202)]

        let results = try await addBatch([entry("A", "album"), entry("A", "song"), entry("A", "album")], to: library)

        XCTAssertEqual(library.postedItems, [AddItem(id: "A", type: .album), AddItem(id: "A", type: .song)])
        XCTAssertEqual(results.map(\.type), ["album", "song", "album"])
        XCTAssertEqual(results.map(\.title), ["Album A", "Song A", "Album A"])
        XCTAssertEqual(results[2], results[0])
    }

    func testOnlyA2xxAnswerCountsAsAdded() async throws {
        let library = FakeLibrary()
        library.outcomes = ["1": .success(202), "2": .success(204), "3": .success(403), "4": .success(301)]

        let results = try await addBatch(
            [entry("1", "album"), entry("2", "album"), entry("3", "album"), entry("4", "album")],
            to: library
        )

        XCTAssertEqual(results.map(\.status), [.added, .added, .failed, .failed])
        XCTAssertNil(results[0].error)
        XCTAssertTrue(results[2].error?.contains("HTTP 403") == true, results[2].error ?? "")
        XCTAssertTrue(results[3].error?.contains("HTTP 301") == true, results[3].error ?? "")
    }

    /// A 303 See Other can point to the result of a `POST` that Apple Music completed.
    func testASeeOtherAnswerIsUnconfirmedUnlikeOtherRedirects() async throws {
        let library = FakeLibrary()
        library.outcomes = ["1": .success(303), "2": .success(301)]

        let results = try await addBatch([entry("1", "album"), entry("2", "album")], to: library)

        XCTAssertEqual(library.posted, ["1", "2"])
        XCTAssertEqual(results.map(\.status), [.unconfirmed, .failed])
        let seeOther = try XCTUnwrap(results[0].error)
        XCTAssertTrue(seeOther.contains("HTTP 303"), seeOther)
        XCTAssertFalse(seeOther.contains("Nothing was added"), seeOther)
        let movedPermanently = try XCTUnwrap(results[1].error)
        XCTAssertTrue(movedPermanently.contains("HTTP 301"), movedPermanently)
        XCTAssertTrue(movedPermanently.contains("Nothing was added"), movedPermanently)
    }

    func testAGatewayTimeoutIsUnconfirmedAndAffectsOnlyItsItem() async throws {
        let library = FakeLibrary()
        library.outcomes = ["1": .success(202), "2": .success(504), "3": .success(202)]

        let results = try await addBatch([entry("1", "album"), entry("2", "album"), entry("3", "album")], to: library)

        XCTAssertEqual(library.posted, ["1", "2", "3"])
        XCTAssertEqual(results.map(\.status), [.added, .unconfirmed, .added])
        XCTAssertTrue(results[1].error?.contains("HTTP 504") == true, results[1].error ?? "")
    }

    func testATimeoutAfterAnAddIsUnconfirmedAndAffectsOnlyItsItem() async throws {
        let library = FakeLibrary()
        library.outcomes = ["2": .failure(URLError(.timedOut))]

        let results = try await addBatch([entry("1", "album"), entry("2", "album"), entry("3", "album")], to: library)

        XCTAssertEqual(library.posted, ["1", "2", "3"])
        XCTAssertEqual(results.map(\.status), [.added, .unconfirmed, .added])
        let message = try XCTUnwrap(results[1].error)
        XCTAssertTrue(message.contains("Couldn't confirm"), message)
        XCTAssertFalse(message.contains("Nothing was added"), message)
    }

    func testErrorsSayWhetherTheRequestWasSent() {
        for code in [URLError.Code.timedOut, .networkConnectionLost, .cancelled, .badServerResponse] {
            XCTAssertEqual(MusicService.libraryAddOutcome(error: URLError(code)).0, .unconfirmed, "\(code)")
        }
        XCTAssertEqual(MusicService.libraryAddOutcome(error: CancellationError()).0, .unconfirmed)
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost] {
            let outcome = MusicService.libraryAddOutcome(error: URLError(code))
            XCTAssertEqual(outcome.0, .failed, "\(code)")
            XCTAssertTrue(outcome.error.contains("Nothing was added"), outcome.error)
        }
        XCTAssertEqual(MusicService.libraryAddOutcome(error: MusicTokenRequestError.userNotSignedIn).0, .failed)
    }

    func testTheLibraryToolAddsWithoutDestroyingAndRepeatsSafely() throws {
        let tool = try XCTUnwrap(MusicService.shared.tools.first { $0.name == "music_library_add" })
        XCTAssertEqual(tool.annotations.readOnlyHint, false)
        XCTAssertEqual(tool.annotations.destructiveHint, false)
        XCTAssertEqual(tool.annotations.idempotentHint, true)
    }

    func testOverlappingCallsRunOneAtATime() async throws {
        let library = FakeLibrary()
        library.catalog = [.album: ["A": album("Album A")]]
        let latch = Latch()
        library.beforeAdd = { _ in await latch.wait() }

        let first = Task { try await self.addBatch([self.entry("A", "album")], to: library) }
        try await waitUntil { library.lookedUp.count == 1 }
        let second = Task { try await self.addBatch([self.entry("A", "album")], to: library) }
        try await waitUntil { await library.waitingCalls == 1 }
        XCTAssertEqual(library.lookedUp.count, 1, "The second call looked up its items during the first call")

        await latch.open()
        let firstResults = try await first.value
        let secondResults = try await second.value

        XCTAssertEqual(library.posted, ["A"])
        XCTAssertEqual(firstResults.map(\.status), [.added])
        XCTAssertEqual(secondResults.map(\.status), [.alreadyInLibrary])
    }

    func testCancellingAWaitingCallStopsItWithoutWaiting() async throws {
        let library = FakeLibrary()
        let latch = Latch()
        library.beforeAdd = { _ in await latch.wait() }

        let first = Task { try await self.addBatch([self.entry("1", "album")], to: library) }
        try await waitUntil { library.lookedUp.count == 1 }
        let second = Task {
            try await self.addBatch([self.entry("2", "album"), self.entry("x", "artist")], to: library)
        }
        try await waitUntil { await library.waitingCalls == 1 }

        second.cancel()
        let secondResults = try await second.value
        XCTAssertEqual(secondResults.map(\.status), [.notSent, .failed])
        XCTAssertTrue(secondResults[0].error?.contains("cancelled") == true, secondResults[0].error ?? "")
        let waiting = await library.waitingCalls
        XCTAssertEqual(waiting, 0)

        await latch.open()
        let firstResults = try await first.value
        XCTAssertEqual(firstResults.map(\.status), [.added])
        XCTAssertEqual(library.posted, ["1"])
        XCTAssertEqual(library.lookedUp.count, 1)
    }

    /// Cancelling removes a waiting call in a separate task,
    /// so the turn can reach the call before it leaves the queue.
    /// The call is cancelled just before the call ahead of it ends,
    /// which usually gives it the turn first; each trial repeats the race.
    func testACallCancelledAsItsTurnComesGivesTheTurnToTheNextCall() async throws {
        for trial in 0 ..< 20 {
            let library = FakeLibrary()
            library.catalog = [
                .album: ["1": album("First"), "2": album("Owned", inLibrary: true), "3": album("Third")]
            ]
            let cancelled = TaskHolder()
            library.afterAdd = { id in
                guard id == "1" else { return }
                cancelled.task?.cancel()
            }
            // Hold the first call's turn until the other two calls wait.
            library.beforeAdd = { id in
                guard id == "1" else { return }
                for _ in 0 ..< 2000 where await library.waitingCalls < 2 {
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }

            let first = Task { try await self.addBatch([self.entry("1", "album")], to: library) }
            try await waitUntil { library.lookedUp.count == 1 }
            let second = Task { try await self.addBatch([self.entry("2", "album")], to: library) }
            cancelled.task = second
            try await waitUntil { await library.waitingCalls == 1 }
            let third = Task { try await self.addBatch([self.entry("3", "album")], to: library) }

            let firstResults = try await value(of: first)
            let secondResults = try await value(of: second)
            let thirdResults = try await value(of: third)

            XCTAssertEqual(firstResults.map(\.status), [.added], "Trial \(trial)")
            XCTAssertEqual(secondResults.map(\.status), [.notSent], "Trial \(trial)")
            XCTAssertTrue(
                secondResults[0].error?.contains("cancelled") == true,
                "Trial \(trial): \(secondResults[0].error ?? "")"
            )
            XCTAssertEqual(thirdResults.map(\.status), [.added], "Trial \(trial)")
            XCTAssertEqual(library.lookedUp, [["1"], ["3"]], "Trial \(trial)")
            XCTAssertEqual(library.posted, ["1", "3"], "Trial \(trial)")
            let waiting = await library.waitingCalls
            XCTAssertEqual(waiting, 0, "Trial \(trial)")
        }
    }

    func testTurningWritesOffStopsAWaitingCall() async throws {
        let library = FakeLibrary()
        let latch = Latch()
        library.beforeAdd = { _ in await latch.wait() }

        let first = Task { try await self.addBatch([self.entry("1", "album")], to: library) }
        try await waitUntil { library.lookedUp.count == 1 }
        let second = Task { try await self.addBatch([self.entry("2", "album")], to: library) }
        try await waitUntil { await library.waitingCalls == 1 }

        library.writesEnabled = false
        await latch.open()

        let firstResults = try await first.value
        XCTAssertEqual(firstResults.map(\.status), [.added])
        let secondResults = try await second.value
        XCTAssertEqual(secondResults.map(\.status), [.notSent])
        XCTAssertTrue(secondResults[0].error?.contains("turned off") == true, secondResults[0].error ?? "")
        XCTAssertEqual(library.posted, ["1"])
    }
}
