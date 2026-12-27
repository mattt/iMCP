import CoreLocation
import CoreText
import Foundation
import ImageIO
import Photos
import XCTest

final class PhotosTests: XCTestCase {
    private typealias Cursor = PhotosService.Cursor

    // MARK: - Fetch arguments

    func testFetchDefaults() throws {
        let request = try PhotosService.fetchRequest(from: [:])
        XCTAssertEqual(request, PhotosService.FetchRequest())
        XCTAssertEqual(request.limit, 30)
        XCTAssertFalse(request.filtersFetchedAssets)
    }

    func testFetchArguments() throws {
        let request = try PhotosService.fetchRequest(from: [
            "album": "Trips",
            "start": "2026-01-01",
            "end": "2026-01-31",
            "mediaType": "photo",
            "subtypes": ["screenshot", "livePhoto"],
            "favorite": true,
            "query": "  beach  ",
            "near": ["latitude": 45.5, "longitude": .int(-122), "radius": 500],
            "limit": .double(5),
        ])
        XCTAssertEqual(request.album, "Trips")
        let calendar = Calendar.current
        XCTAssertEqual(request.startDate, calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        XCTAssertEqual(request.endDate, calendar.date(from: DateComponents(year: 2026, month: 2, day: 1)))
        XCTAssertEqual(request.mediaType, .photo)
        XCTAssertEqual(request.subtypes, [.screenshot, .livePhoto])
        XCTAssertTrue(request.favoritesOnly)
        XCTAssertEqual(request.query, "beach")
        XCTAssertEqual(request.near, PhotosService.Region(latitude: 45.5, longitude: -122, radius: 500))
        XCTAssertEqual(request.limit, 5)
        XCTAssertTrue(request.filtersFetchedAssets)
    }

    func testInvalidFetchArgumentsAreErrors() {
        let invalid: [[String: Value]] = [
            ["limit": 0],
            ["limit": .double(1.5)],
            ["limit": "10"],
            ["mediaType": "audio"],
            ["subtypes": []],
            ["subtypes": ["selfie"]],
            ["subtypes": "screenshot"],
            ["favorite": "yes"],
            ["query": "   "],
            ["start": "yesterday"],
            ["cursor": "not a cursor"],
            ["near": ["latitude": 91, "longitude": 0, "radius": 10]],
            ["near": ["latitude": 0, "longitude": 181, "radius": 10]],
            ["near": ["latitude": 0, "longitude": 0, "radius": 0]],
            ["near": ["latitude": 0, "longitude": 0]],
            ["near": ["latitude": 0, "longitude": 0, "radius": 10, "unit": "km"]],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.fetchRequest(from: arguments), "\(arguments)") { error in
                XCTAssertTrue(
                    error.localizedDescription.hasPrefix("Invalid argument: "),
                    error.localizedDescription
                )
            }
        }
    }

    func testQueryErrorNamesMacOS27() {
        let message = PhotosService.PhotosError.queryNeedsMacOS27.localizedDescription
        XCTAssertTrue(message.contains("macOS 27"), message)
    }

    // MARK: - Predicate

    func testPredicateWithoutArgumentsMatchesPhotosAndVideos() {
        let predicate = PhotosService.FetchRequest().predicate
        XCTAssertTrue(predicate.evaluate(with: asset(mediaType: .image)))
        XCTAssertTrue(predicate.evaluate(with: asset(mediaType: .video)))
        XCTAssertFalse(predicate.evaluate(with: asset(mediaType: .audio)))
    }

    func testPredicateUsesOnlyKeysThatPhotoKitAccepts() {
        var request = PhotosService.FetchRequest()
        request.startDate = Date(timeIntervalSinceReferenceDate: 0)
        request.endDate = Date(timeIntervalSinceReferenceDate: 100)
        request.mediaType = .video
        request.subtypes = [.slomo]
        request.favoritesOnly = true
        request.cursor = Cursor(creationDate: Date(timeIntervalSinceReferenceDate: 50), localIdentifier: "A")
        let accepted: Set<String> = [
            "localIdentifier", "creationDate", "modificationDate", "mediaType", "mediaSubtypes",
            "duration", "pixelWidth", "pixelHeight", "isFavorite", "isHidden", "burstIdentifier",
        ]
        XCTAssertTrue(keyPaths(in: request.predicate).isSubset(of: accepted), "\(request.predicate)")
    }

    func testPredicateFiltersMediaTypeSubtypesAndFavorites() {
        var request = PhotosService.FetchRequest()
        request.mediaType = .photo
        request.subtypes = [.screenshot, .hdr]
        request.favoritesOnly = true
        let predicate = request.predicate

        XCTAssertTrue(predicate.evaluate(with: asset(subtypes: .photoScreenshot, favorite: true)))
        XCTAssertTrue(predicate.evaluate(with: asset(subtypes: [.photoHDR, .photoLive], favorite: true)))
        XCTAssertFalse(predicate.evaluate(with: asset(subtypes: .photoLive, favorite: true)))
        XCTAssertFalse(predicate.evaluate(with: asset(subtypes: .photoScreenshot, favorite: false)))
        XCTAssertFalse(
            predicate.evaluate(with: asset(mediaType: .video, subtypes: .photoScreenshot, favorite: true))
        )
    }

    func testPredicateFiltersDatesAndCursor() {
        var request = PhotosService.FetchRequest()
        request.startDate = Date(timeIntervalSinceReferenceDate: 10)
        request.endDate = Date(timeIntervalSinceReferenceDate: 20)
        XCTAssertTrue(request.predicate.evaluate(with: asset(date: 10)))
        XCTAssertTrue(request.predicate.evaluate(with: asset(date: 19.5)))
        XCTAssertFalse(request.predicate.evaluate(with: asset(date: 9.9)))
        XCTAssertFalse(request.predicate.evaluate(with: asset(date: 20)))

        request.cursor = Cursor(creationDate: Date(timeIntervalSinceReferenceDate: 15), localIdentifier: "M")
        XCTAssertTrue(request.predicate.evaluate(with: asset(date: 15)))
        XCTAssertFalse(request.predicate.evaluate(with: asset(date: 15.5)))
    }

    // MARK: - Cursor

    func testCursorRoundTripsExactly() throws {
        let date = Date(timeIntervalSinceReferenceDate: 816_542_831.716_135_1)
        let cursor = Cursor(creationDate: date, localIdentifier: "6F1E3C2A-0000-4000-8000-000000000001/L0/001")
        let decoded = try XCTUnwrap(Cursor(cursor.description))
        XCTAssertEqual(decoded, cursor)
        XCTAssertEqual(decoded.creationDate.timeIntervalSinceReferenceDate, date.timeIntervalSinceReferenceDate)
        XCTAssertFalse(cursor.description.contains("/"))
        XCTAssertFalse(cursor.description.contains("="))
    }

    func testMalformedCursorsAreRejected() {
        XCTAssertNil(Cursor(""))
        XCTAssertNil(Cursor("%%%"))
        XCTAssertNil(Cursor(Data("12.5".utf8).base64EncodedString()))
        XCTAssertNil(Cursor(Data("12.5\n".utf8).base64EncodedString()))
        XCTAssertNil(Cursor(Data("soon\nA/L0/001".utf8).base64EncodedString()))
        XCTAssertNil(Cursor(Data("inf\nA/L0/001".utf8).base64EncodedString()))
    }

    // MARK: - Paging

    private struct Item: Equatable {
        var id: String
        var date: Double?
    }

    /// Pages through items until the end, applying the cursor predicate as PhotoKit would.
    private func allPages(
        _ items: [Item],
        limit: Int,
        scanLimit: Int? = nil,
        matches: (Item) -> Bool = { _ in true }
    ) -> [[String]] {
        var pages: [[String]] = []
        var cursor: Cursor?
        repeat {
            let candidates = items.filter { item in
                guard let cursor, let date = item.date else { return true }
                return date <= cursor.creationDate.timeIntervalSinceReferenceDate
            }
            let page = PhotosService.page(
                count: candidates.count,
                item: { candidates[$0] },
                key: key(of:),
                after: cursor,
                limit: limit,
                scanLimit: scanLimit,
                matches: matches
            )
            pages.append(page.items.map(\.id))
            cursor = page.nextCursor.flatMap { Cursor($0.description) }
        } while cursor != nil && pages.count < 100
        return pages
    }

    /// Items with identifiers from a format and dates that fall by one from the first item to the last.
    private func descendingItems(count: Int, format: String, firstDate: Double) -> [Item] {
        var items: [Item] = []
        for index in 0 ..< count {
            let id: String = String(format: format, index)
            let date: Double = firstDate - Double(index)
            items.append(Item(id: id, date: date))
        }
        return items
    }

    private func key(of item: Item) -> Cursor? {
        item.date.map { Cursor(creationDate: Date(timeIntervalSinceReferenceDate: $0), localIdentifier: item.id) }
    }

    func testPagesOrderItemsWithTheSameDateByIdentifier() {
        // Items with equal dates arrive in no particular order from the fetch.
        let items = [
            Item(id: "E", date: 30),
            Item(id: "B", date: 20), Item(id: "D", date: 20), Item(id: "A", date: 20), Item(id: "C", date: 20),
            Item(id: "F", date: 10),
        ]
        let pages = allPages(items, limit: 2)
        XCTAssertEqual(pages, [["E", "D"], ["C", "B"], ["A", "F"]])
    }

    func testPagesNeitherRepeatNorDropItems() {
        // Runs of four items share a date, newest first, with identifiers in no particular order.
        var items: [Item] = []
        for index in 0 ..< 50 {
            let id: String = String(format: "%03d", (index * 37) % 50)
            let date: Double = Double(12 - index / 4)
            items.append(Item(id: id, date: date))
        }
        for limit in [1, 3, 7, 30, 60] {
            let pages: [[String]] = allPages(items, limit: limit)
            let ids: [String] = pages.flatMap { $0 }
            XCTAssertEqual(ids.count, 50, "limit \(limit)")
            XCTAssertEqual(Set(ids).count, 50, "limit \(limit)")
        }
    }

    func testANewPhotoDoesNotShiftLaterPages() {
        var items = [Item(id: "C", date: 30), Item(id: "B", date: 20), Item(id: "A", date: 10)]
        let first = PhotosService.page(
            count: items.count,
            item: { items[$0] },
            key: key(of:),
            after: nil,
            limit: 2
        )
        XCTAssertEqual(first.items.map(\.id), ["C", "B"])
        let cursor = try? XCTUnwrap(first.nextCursor)

        items.insert(Item(id: "N", date: 40), at: 0)
        let second = PhotosService.page(
            count: items.count,
            item: { items[$0] },
            key: key(of:),
            after: cursor,
            limit: 2
        )
        XCTAssertEqual(second.items.map(\.id), ["A"])
        XCTAssertNil(second.nextCursor)
    }

    func testLastPageHasNoCursor() {
        let items = [Item(id: "B", date: 20), Item(id: "A", date: 10)]
        let page = PhotosService.page(count: items.count, item: { items[$0] }, key: key(of:), after: nil, limit: 2)
        XCTAssertEqual(page.items.map(\.id), ["B", "A"])
        XCTAssertNil(page.nextCursor)
    }

    func testItemsWithoutDatesAreSkipped() {
        let items = [Item(id: "B", date: 20), Item(id: "X", date: nil), Item(id: "A", date: 10)]
        XCTAssertEqual(allPages(items, limit: 5), [["B", "A"]])
    }

    func testFilteredPagingStopsAtTheScanLimitWithACursor() {
        let items: [Item] = descendingItems(count: 20, format: "%02d", firstDate: 100)
        let even: (Item) -> Bool = { Int($0.id)! % 2 == 0 }

        let first = PhotosService.page(
            count: items.count,
            item: { items[$0] },
            key: key(of:),
            after: nil,
            limit: 30,
            scanLimit: 5,
            matches: even
        )
        XCTAssertEqual(first.items.map(\.id), ["00", "02", "04"])
        XCTAssertEqual(first.nextCursor?.localIdentifier, "04")

        let pages = allPages(items, limit: 30, scanLimit: 5, matches: even)
        let ids: [String] = pages.flatMap { $0 }
        let expected: [String] = stride(from: 0, to: 20, by: 2).map { (index: Int) -> String in
            String(format: "%02d", index)
        }
        XCTAssertEqual(ids, expected)
        XCTAssertEqual(pages.count, 4)
    }

    func testFullPageDoesNotReadTheNextRun() {
        let items: [Item] = descendingItems(count: 100, format: "%03d", firstDate: 1000)
        var reads: [Int] = []
        let page = PhotosService.page(
            count: items.count,
            item: { index in
                reads.append(index)
                return items[index]
            },
            key: key(of:),
            after: nil,
            limit: 2
        )
        XCTAssertEqual(page.items.map(\.id), ["000", "001"])
        // The third item ends the second item's run of equal dates.
        XCTAssertEqual(reads, [0, 1, 2])
        XCTAssertEqual(page.nextCursor?.localIdentifier, "001")
    }

    func testScanLimitIsExceededByAtMostOneRunOfEqualDates() {
        // Three items with their own dates, a run of 20 with one date, then 10 more.
        var items: [Item] = descendingItems(count: 3, format: "a%d", firstDate: 1000)
        for index in 0 ..< 20 {
            items.append(Item(id: String(format: "b%02d", index), date: 500))
        }
        items += descendingItems(count: 10, format: "c%d", firstDate: 100)
        var reads = 0
        let page = PhotosService.page(
            count: items.count,
            item: { index in
                reads += 1
                return items[index]
            },
            key: key(of:),
            after: nil,
            limit: 30,
            scanLimit: 5,
            matches: { _ in false }
        )
        XCTAssertEqual(page.items, [])
        // The run is read whole, with the item after it, though only 2 of its items are examined.
        XCTAssertEqual(reads, 3 + 20 + 1)
        XCTAssertEqual(page.nextCursor?.localIdentifier, "b18")

        reads = 0
        let distinct: [Item] = descendingItems(count: 100, format: "%03d", firstDate: 1000)
        _ = PhotosService.page(
            count: distinct.count,
            item: { index in
                reads += 1
                return distinct[index]
            },
            key: key(of:),
            after: nil,
            limit: 30,
            scanLimit: 5,
            matches: { _ in false }
        )
        XCTAssertEqual(reads, 6)
    }

    // MARK: - Filters

    func testRegionContainsNearbyLocationsOnly() {
        let region = PhotosService.Region(latitude: 45.5152, longitude: -122.6784, radius: 1000)
        XCTAssertTrue(region.contains(CLLocation(latitude: 45.5200, longitude: -122.6784)))
        XCTAssertFalse(region.contains(CLLocation(latitude: 45.5300, longitude: -122.6784)))
        XCTAssertFalse(region.contains(nil))
        XCTAssertFalse(region.contains(CLLocation(latitude: 200, longitude: 0)))
    }

    func testQueryMatchesCaptionKeywordsAndFilenameWithoutCaseOrDiacritics() {
        XCTAssertTrue(
            PhotosService.matches(query: "cafe", caption: "Lunch at the Café", keywords: [], filename: nil)
        )
        XCTAssertTrue(
            PhotosService.matches(query: "BEACH", caption: nil, keywords: ["sunset", "beach"], filename: nil)
        )
        XCTAssertTrue(
            PhotosService.matches(query: "img_12", caption: nil, keywords: [], filename: "IMG_1234.HEIC")
        )
        XCTAssertFalse(
            PhotosService.matches(query: "dog", caption: "A cat", keywords: ["pets"], filename: "IMG_1.JPG")
        )
    }

    // MARK: - Albums

    private typealias Album = PhotosService.Album
    private typealias AlbumCursor = PhotosService.AlbumCursor

    private func album(
        _ id: String,
        _ name: String?,
        _ kind: Album.Kind = .album,
        in parentID: String? = nil
    ) -> Album {
        Album(id: id, name: name, kind: kind, parentID: parentID, numberOfItems: kind == .folder ? nil : 1)
    }

    /// A library with a nested folder, every kind at the top level, and an album without a name.
    private var library: [Album] {
        [
            album("trips", "Trips", .folder),
            album("familia", "Família"),
            album("recents", "Recents", .smartAlbum),
            album("shared", "Shared Stuff", .sharedAlbum),
            album("unnamed", nil),
            album("paris", "Paris", in: "trips"),
            album("crawl", "café crawl", in: "trips"),
            album("europe", "Europe", .folder, in: "trips"),
            album("rome", "Rome", in: "europe"),
            album("roma", "Cafe Roma", in: "europe"),
        ]
    }

    private func albumIDs(_ arguments: [String: Value], in albums: [Album]? = nil) throws -> [String] {
        let request = try PhotosService.albumListRequest(from: arguments)
        return try PhotosService.albumPage(of: albums ?? library, for: request).items.map(\.id)
    }

    func testAlbumListDefaults() throws {
        let request = try PhotosService.albumListRequest(from: [:])
        XCTAssertEqual(request, PhotosService.AlbumListRequest())
        XCTAssertEqual(request.limit, 100)
    }

    func testAlbumListWithoutArgumentsHasTheTopLevel() throws {
        XCTAssertEqual(try albumIDs([:]), ["unnamed", "familia", "recents", "shared", "trips"])
    }

    func testAlbumListHasTheChildrenOfAFolderByIDOrName() throws {
        let expected: [String] = ["crawl", "europe", "paris"]
        XCTAssertEqual(try albumIDs(["folder": "trips"]), expected)
        XCTAssertEqual(try albumIDs(["folder": "TRÍPS"]), expected)
        XCTAssertEqual(try albumIDs(["folder": "europe"]), ["roma", "rome"])

        let request = try PhotosService.albumListRequest(from: ["folder": "Trips"])
        let page = try PhotosService.albumPage(of: library, for: request)
        XCTAssertEqual(page.folder?.id, "trips")
        XCTAssertNil(page.nextCursor)
    }

    func testAlbumQueryMatchesEveryLevelWithoutCaseOrDiacritics() throws {
        XCTAssertEqual(Set(try albumIDs(["query": "CAFE"])), ["crawl", "roma"])
        XCTAssertEqual(Set(try albumIDs(["query": "famil"])), ["familia"])
        XCTAssertEqual(try albumIDs(["query": "  ROM  "]), ["roma", "rome"])
    }

    func testAlbumQueryWithAFolderMatchesOnlyItsChildren() throws {
        XCTAssertEqual(try albumIDs(["folder": "trips", "query": "Café"]), ["crawl"])
        XCTAssertEqual(try albumIDs(["folder": "trips", "query": "rome"]), [])
    }

    func testAlbumKindsFilterTheList() throws {
        XCTAssertEqual(try albumIDs(["kind": ["folder"]]), ["trips"])
        XCTAssertEqual(try albumIDs(["kind": ["smartAlbum", "sharedAlbum"]]), ["recents", "shared"])
        XCTAssertEqual(try albumIDs(["query": "e", "kind": ["folder"]]), ["europe"])
    }

    func testAlbumsAreOrderedByNameThenIdentifier() throws {
        let albums = [
            album("b", "Summer"),
            album("c", "Album 10"),
            album("a", "Summer"),
            album("d", "Album 2"),
            album("e", nil),
        ]
        XCTAssertEqual(try albumIDs([:], in: albums), ["e", "d", "c", "a", "b"])
    }

    func testFoldersCountTheirDirectChildren() {
        let counted: [Album] = PhotosService.countingFolderChildren(library + [album("empty", "Empty", .folder)])
        let counts: [String: Int?] = Dictionary(uniqueKeysWithValues: counted.map { ($0.id, $0.numberOfItems) })
        XCTAssertEqual(counts["trips"], 3)
        XCTAssertEqual(counts["europe"], 2)
        XCTAssertEqual(counts["empty"], 0)
        XCTAssertEqual(counts["paris"], 1)
    }

    func testAlbumCursorRoundTrips() throws {
        let cursor = AlbumCursor(name: "Line one\nLine two/ü+", id: "6F1E3C2A-0000-4000-8000-000000000001/L0/040")
        let decoded = try XCTUnwrap(AlbumCursor(cursor.description))
        XCTAssertEqual(decoded, cursor)
        XCTAssertFalse(cursor.description.contains("/"))
        XCTAssertFalse(cursor.description.contains("="))
        XCTAssertEqual(AlbumCursor(AlbumCursor(name: "", id: "A").description), AlbumCursor(name: "", id: "A"))
    }

    func testAlbumPagesCoverEveryItemOnce() throws {
        var albums: [Album] = []
        for index in (1 ... 25).reversed() {
            let id: String = String(format: "%02d", index)
            albums.append(album(id, "Album \(index)"))
        }
        var pages: [[String]] = []
        var cursor: String?
        repeat {
            var arguments: [String: Value] = ["limit": 10]
            if let cursor {
                arguments["cursor"] = .string(cursor)
            }
            let request = try PhotosService.albumListRequest(from: arguments)
            let page = try PhotosService.albumPage(of: albums, for: request)
            pages.append(page.items.map(\.id))
            cursor = page.nextCursor?.description
        } while cursor != nil && pages.count < 10
        XCTAssertEqual(pages.map(\.count), [10, 10, 5])
        let ids: [String] = pages.flatMap { $0 }
        let expected: [String] = (1 ... 25).map { String(format: "%02d", $0) }
        XCTAssertEqual(ids, expected)
    }

    func testANewAlbumDoesNotShiftLaterPages() throws {
        var albums = [album("a", "A"), album("c", "C"), album("e", "E")]
        let first = try PhotosService.albumPage(
            of: albums,
            for: PhotosService.AlbumListRequest(limit: 2)
        )
        XCTAssertEqual(first.items.map(\.id), ["a", "c"])
        let cursor = try XCTUnwrap(first.nextCursor)

        albums += [album("b", "B"), album("d", "D")]
        let request = try PhotosService.albumListRequest(from: ["limit": 2, "cursor": .string(cursor.description)])
        let second = try PhotosService.albumPage(of: albums, for: request)
        XCTAssertEqual(second.items.map(\.id), ["d", "e"])
        XCTAssertNil(second.nextCursor)
    }

    func testInvalidAlbumListArgumentsAreErrors() {
        let invalid: [[String: Value]] = [
            ["limit": 0],
            ["limit": "10"],
            ["query": ""],
            ["query": "   "],
            ["kind": []],
            ["kind": ["playlist"]],
            ["kind": "album"],
            ["cursor": "not a cursor"],
            ["cursor": .string(Data("\nName".utf8).base64EncodedString())],
            ["folder": 3],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.albumListRequest(from: arguments), "\(arguments)") { error in
                XCTAssertTrue(
                    error.localizedDescription.hasPrefix("Invalid argument: "),
                    error.localizedDescription
                )
            }
        }
    }

    func testUnknownFolderIsAnError() {
        XCTAssertThrowsError(try albumIDs(["folder": "Winter"])) { error in
            XCTAssertTrue(error.localizedDescription.contains("photos_albums_list"), error.localizedDescription)
        }
    }

    func testFolderThatNamesAnAlbumIsAnError() {
        for folder in ["paris", "PARIS"] {
            XCTAssertThrowsError(try albumIDs(["folder": .string(folder)])) { error in
                XCTAssertTrue(error.localizedDescription.contains("is an album"), error.localizedDescription)
            }
        }
    }

    func testFolderNameOfSeveralFoldersIsAnError() {
        let albums = library + [album("trips2", "trips", .folder)]
        XCTAssertThrowsError(try albumIDs(["folder": "Trips"], in: albums)) { error in
            XCTAssertTrue(error.localizedDescription.contains("trips2"), error.localizedDescription)
        }
    }

    // MARK: - Values

    func testDurationsUseISO8601() {
        XCTAssertEqual(PhotosService.iso8601Duration(0), "PT0S")
        XCTAssertEqual(PhotosService.iso8601Duration(5.54), "PT5.5S")
        XCTAssertEqual(PhotosService.iso8601Duration(65), "PT1M5S")
        XCTAssertEqual(PhotosService.iso8601Duration(3600), "PT1H")
        XCTAssertEqual(PhotosService.iso8601Duration(3725.25), "PT1H2M5.3S")
        XCTAssertNil(PhotosService.iso8601Duration(.nan))
        XCTAssertNil(PhotosService.iso8601Duration(-1))
    }

    func testSubtypesAreNamed() {
        XCTAssertEqual(
            PhotosService.Subtype.subtypes(in: [.photoLive, .photoHDR, .videoStreamed]),
            [.livePhoto, .hdr]
        )
        XCTAssertEqual(PhotosService.Subtype.subtypes(in: []), [])
    }

    #if compiler(>=6.4)
        func testAnimationSubtypeMatchesTheSDK() {
            // The Xcode 26 SDK does not declare `.photoAnimation`, so the service uses its value.
            XCTAssertEqual(
                PhotosService.Subtype.animation.mediaSubtype.rawValue,
                PHAssetMediaSubtype.photoAnimation.rawValue
            )
        }
    #endif

    func testGeoCoordinatesIncludeKnownElevation() {
        let withElevation = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2),
            altitude: 30,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: Date()
        )
        let object = PhotosService.geoCoordinates(withElevation)?.objectValue
        XCTAssertEqual(object?["@type"], "GeoCoordinates")
        XCTAssertEqual(object?["latitude"], .double(1))
        XCTAssertEqual(object?["elevation"], .double(30))

        let withoutElevation = CLLocation(latitude: 1, longitude: 2)
        XCTAssertNil(PhotosService.geoCoordinates(withoutElevation)?.objectValue?["elevation"])
    }

    // MARK: - Image arguments

    func testImageArguments() throws {
        let defaults = try PhotosService.imageRequest(from: ["id": "A/L0/001"])
        XCTAssertEqual(defaults, PhotosService.ImageRequest(id: "A/L0/001"))
        XCTAssertEqual(defaults.maxDimension, 1024)

        let reference = try PhotosService.imageRequest(from: [
            "id": "A/L0/001", "maxDimension": 4096, "original": true, "output": "reference", "fullSize": true,
        ])
        XCTAssertEqual(reference.output, .reference)
        XCTAssertTrue(reference.fullSize)
        XCTAssertTrue(reference.original)
    }

    func testInvalidImageArgumentsAreErrors() {
        let invalid: [[String: Value]] = [
            [:],
            ["id": ""],
            ["id": 12],
            ["id": "A", "maxDimension": 0],
            ["id": "A", "maxDimension": 4097],
            ["id": "A", "output": "url"],
            ["id": "A", "fullSize": true],
            ["id": "A", "output": "image", "fullSize": true],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.imageRequest(from: arguments), "\(arguments)")
        }
    }

    func testContactSheetArguments() throws {
        let request = try PhotosService.contactSheetRequest(from: ["ids": ["B", "A"], "output": "reference"])
        XCTAssertEqual(request.ids, ["B", "A"])
        XCTAssertEqual(request.output, .reference)

        let tooMany = Value.array((0 ... 30).map { .string("\($0)") })
        for arguments: [String: Value] in [[:], ["ids": []], ["ids": tooMany], ["ids": ["A", 2]], ["ids": "A"]] {
            XCTAssertThrowsError(try PhotosService.contactSheetRequest(from: arguments), "\(arguments)")
        }
    }

    func testContactSheetErrorNamesThePosition() {
        let message = PhotosService.PhotosError.contactSheetPhotoNotFound("X/L0/001", position: 3)
            .localizedDescription
        XCTAssertTrue(message.contains("X/L0/001"), message)
        XCTAssertTrue(message.contains("position 3"), message)
    }

    func testTargetSizeFitsTheLongestEdgeWithoutEnlarging() {
        XCTAssertEqual(
            PhotosService.targetSize(width: 4032, height: 3024, maxDimension: 1024),
            CGSize(width: 1024, height: 768)
        )
        XCTAssertEqual(
            PhotosService.targetSize(width: 3024, height: 4032, maxDimension: 1024),
            CGSize(width: 768, height: 1024)
        )
        XCTAssertEqual(
            PhotosService.targetSize(width: 640, height: 480, maxDimension: 1024),
            CGSize(width: 640, height: 480)
        )
        XCTAssertEqual(
            PhotosService.targetSize(width: 0, height: 0, maxDimension: 512),
            CGSize(width: 512, height: 512)
        )
    }

    // MARK: - Analysis

    private typealias Analysis = PhotosService.Analysis

    func testAnalysisArguments() throws {
        let defaults = try PhotosService.analysisRequest(from: ["ids": ["A"]])
        XCTAssertEqual(defaults.features, [.labels, .text, .animals])

        let request = try PhotosService.analysisRequest(from: ["ids": ["B", "A"], "features": ["labels", "animals"]])
        XCTAssertEqual(request.ids, ["B", "A"])
        XCTAssertEqual(request.features, [.labels, .animals])

        let ids = (0 ..< 30).map { Value.string("\($0)") }
        XCTAssertEqual(try PhotosService.analysisRequest(from: ["ids": .array(ids)]).ids.count, 30)
        let invalid: [[String: Value]] = [
            [:], ["ids": "A"], ["ids": []], ["ids": .array(ids + ["30"])], ["ids": ["A", 2]], ["ids": ["A", ""]],
            ["ids": ["A"], "features": []], ["ids": ["A"], "features": "text"],
            ["ids": ["A"], "features": ["labels", "faces"]], ["ids": ["A"], "features": [1]],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.analysisRequest(from: arguments), "\(arguments)")
        }
    }

    func testAnalyzeIsAReadOnlyTool() throws {
        let tool = try XCTUnwrap(PhotosService.shared.tools.first { $0.name == "photos_analyze" })
        XCTAssertEqual(tool.annotations.readOnlyHint, true)
        XCTAssertFalse(tool.isWrite)
    }

    func testTopLabelsDropLowConfidenceAndKeepTen() {
        var labels = (0 ..< 15).map { Analysis.Label(name: "label\($0)", confidence: 0.2 + Float($0) / 100) }
        labels.append(Analysis.Label(name: "housewares", confidence: 0.001))
        XCTAssertEqual(PhotosService.topLabels(labels).map(\.name), (5 ..< 15).reversed().map { "label\($0)" })
        XCTAssertEqual(PhotosService.topLabels([labels[15]]), [])
    }

    func testAnalysisListHasOnlyTheRequestedFeaturesAndTheErrors() {
        let list = PhotosService.analysisList(
            ids: ["A", "B", "C"],
            results: [
                .success(
                    Analysis(
                        labels: [.init(name: "eagle", confidence: 0.98765)],
                        text: ["PLATFORM 4", "Departs 14:32"]
                    )
                ),
                .failure(.photoNotFound("B")),
                .success(Analysis(animals: [])),
            ],
            videoIDs: ["C"]
        )
        XCTAssertEqual(
            list,
            .object([
                "@context": "https://schema.org",
                "@type": "ItemList",
                "numberOfItems": 3,
                "itemListElement": [
                    [
                        "@type": "ImageObject",
                        "@id": "A",
                        "labels": [["name": "eagle", "confidence": .double(0.99)]],
                        "text": "PLATFORM 4\nDeparts 14:32",
                    ],
                    ["@id": "B", "error": "No photo or video has the identifier B"],
                    ["@type": "VideoObject", "@id": "C", "animals": []],
                ],
            ])
        )
    }

    func testLongTextIsCutAndSaysSo() {
        let line = String(repeating: "é", count: 999)
        let whole = Analysis(text: [line, line + "é"]).properties
        XCTAssertEqual(whole, ["text": .string("\(line)\n\(line)é")])

        let cut = Analysis(text: [line, line + "é", "more"]).properties
        XCTAssertEqual(cut, ["text": .string("\(line)\n\(line)é"), "textTruncated": true])
    }

    func testAPhotoThatFailsLeavesTheOthers() async throws {
        let ids = (0 ..< 12).map { "\($0)" }
        let results = try await PhotosService.analyses(of: ids) { id in
            switch id {
            case "1": throw PhotosService.PhotosError.timedOut(id)
            // Vision can stop a request on its own, when the call isn't cancelled.
            case "2": throw CancellationError()
            case "3": throw NSError(domain: "Vision", code: 9, userInfo: [NSLocalizedDescriptionKey: "/private/path"])
            default: return Analysis(text: [id])
            }
        }
        XCTAssertEqual(results.count, 12)
        for (index, result) in results.enumerated() {
            switch result {
            case .success(let analysis):
                XCTAssertFalse((1 ... 3).contains(index))
                XCTAssertEqual(analysis.text, ["\(index)"])
            case .failure(let error):
                XCTAssertTrue((1 ... 3).contains(index), error.localizedDescription)
                XCTAssertFalse(error.localizedDescription.contains("/private/path"))
            }
        }
    }

    func testAnUnknownVisionErrorIsDescribedForItsPhotoOnly() async throws {
        // Vision throws an error like this, which isn't public, where it can't recognize text.
        enum TextRecognitionError: Error { case unknownError }

        let work = PhotosService.VisionWork(maxRunning: 2)
        let results = try await PhotosService.analyses(of: ["A", "B"]) { id in
            try await work.run(id: id, until: .now + .seconds(30)) {
                if id == "A" { throw TextRecognitionError.unknownError }
                return Analysis(text: [id])
            }
        }
        let items = try XCTUnwrap(
            PhotosService.analysisList(ids: ["A", "B"], results: results).objectValue?["itemListElement"]?.arrayValue
        )
        let error = try XCTUnwrap(items[0].objectValue?["error"]?.stringValue)
        XCTAssertTrue(error.hasPrefix("Vision could not analyze the photo with identifier A"), error)
        XCTAssertFalse(error.contains("unknownError"), error)
        XCTAssertEqual(items[1], ["@type": "ImageObject", "@id": "B", "text": "B"])
    }

    func testPhotosNotStartedInTimeSaySo() async throws {
        let ids = (0 ..< 6).map { "\($0)" }
        let results = try await PhotosService.analyses(of: ids, budget: .milliseconds(200)) { _ in
            try await Task.sleep(for: .milliseconds(400))
            return Analysis()
        }
        XCTAssertEqual(try results.prefix(4).map { try $0.get() }, Array(repeating: Analysis(), count: 4))
        for result in results.suffix(2) {
            XCTAssertThrowsError(try result.get()) {
                XCTAssertTrue($0.localizedDescription.contains("call it again"), $0.localizedDescription)
            }
        }
    }

    func testASmallCallWaitsLongerForEachPhoto() {
        XCTAssertEqual(PhotosService.analysisRequestTimeout(photoCount: 1), .seconds(35))
        XCTAssertEqual(PhotosService.analysisRequestTimeout(photoCount: 4), .seconds(35))
        XCTAssertEqual(PhotosService.analysisRequestTimeout(photoCount: 5), .seconds(10))

        // Only a call that didn't have the longer wait is told to ask for fewer photos.
        for (photoCount, suggestsFewer) in [(1, false), (4, false), (5, true)] {
            let message = PhotosService.PhotosError.analysisDownloadStopped("A", photoCount: photoCount)
                .localizedDescription
            XCTAssertTrue(message.contains("photo_image_fetch"), message)
            XCTAssertEqual(message.contains("photos_analyze"), suggestsFewer, message)
        }
    }

    /// Work that ignores cancellation, as Vision does while it prepares a model, until the test opens it.
    private actor Gate {
        private(set) var entered = 0
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            entered += 1
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    func testPhotosThatVisionHoldsPastTheDeadlineLeaveTheOthersAndDoNotPileUp() async throws {
        let gate = Gate()
        let work = PhotosService.VisionWork(maxRunning: 3)

        // Two photos hold two of the three places, and more calls take no more than the third.
        for _ in 0 ..< 3 {
            let deadline = ContinuousClock.now + .seconds(1)
            let results = try await PhotosService.analyses(of: ["held", "held", "done"]) { id in
                try await work.run(id: id, until: deadline) {
                    if id == "held" { await gate.pass() }
                    return Analysis(text: [id])
                }
            }
            for result in results.prefix(2) {
                XCTAssertThrowsError(try result.get()) {
                    XCTAssertTrue($0.localizedDescription.contains("preparing its models"), $0.localizedDescription)
                }
            }
        }
        let entered = await gate.entered
        XCTAssertLessThanOrEqual(entered, 3)

        // When Vision returns, the places are free again.
        await gate.open()
        let analysis = try await work.run(id: "A", until: .now + .seconds(30)) { Analysis(text: ["A"]) }
        XCTAssertEqual(analysis.text, ["A"])
    }

    func testCancellingDoesNotWaitForVision() async throws {
        let gate = Gate()
        let work = PhotosService.VisionWork(maxRunning: 1)
        let task = Task {
            try await PhotosService.analyses(of: ["A"]) { id in
                try await work.run(id: id, until: .now + .seconds(600)) {
                    await gate.pass()
                    return Analysis()
                }
            }
        }
        while await gate.entered == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("The analysis finished instead of being cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        await gate.open()
    }

    func testCancellingEndsTheWholeAnalysis() async throws {
        let started = expectation(description: "started")
        started.expectedFulfillmentCount = 4
        let task = Task {
            try await PhotosService.analyses(of: (0 ..< 30).map { "\($0)" }) { _ in
                started.fulfill()
                try await Task.sleep(for: .seconds(60))
                return Analysis()
            }
        }
        await fulfillment(of: [started], timeout: 10)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("The analysis finished instead of being cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// Finds the text in an image, or skips the test if Vision can't recognize text on this machine,
    /// as on GitHub's macOS 27 runners. Any other error, or a wrong text, still fails the test.
    ///
    /// The error's type isn't public, so this knows it by its name.
    private func recognizeText(in image: CGImage) async throws -> [String]? {
        do {
            return try await PhotosService.analyze(image, features: [.text]).text
        } catch let error where String(describing: error) == "unknownError" {
            throw XCTSkip("Vision can't recognize text on this machine: \(error) (\((error as NSError).domain))")
        }
    }

    func testVisionReadsARenderedSign() async throws {
        let sign = signImage("WET PAINT", width: 1024, height: 768)
        let text = try await recognizeText(in: sign)
        XCTAssertEqual(text?.joined(separator: " "), "WET PAINT")

        let analysis = try await PhotosService.analyze(sign, features: [.labels, .text, .animals])
        XCTAssertEqual(analysis.text?.joined(separator: " "), "WET PAINT")
        XCTAssertNotNil(analysis.labels)
        XCTAssertEqual(analysis.animals, [])

        let labels = try await PhotosService.analyze(sign, features: [.labels])
        XCTAssertEqual(labels.labels, analysis.labels)
        XCTAssertNil(labels.text)
        XCTAssertNil(labels.animals)
    }

    func testVisionReadsTextThatIsNotInEnglish() async throws {
        let sign = signImage("新宿駅", width: 1024, height: 768)
        let text = try await recognizeText(in: sign)
        XCTAssertEqual(text, ["新宿駅"])
    }

    func testCancelledVisionRequestThrowsCancellationError() async {
        let page = signImage(
            String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 40),
            width: 2048,
            height: 1536,
            fontSize: 40
        )
        // The task is cancelled before Vision starts, so the test doesn't depend on Vision's speed.
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await PhotosService.analyze(page, features: [.text])
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("The analysis finished instead of being cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func testWarmUpImageHasTextThatVisionReads() async throws {
        let image = try XCTUnwrap(PhotosService.warmUpImage())
        let text = try await recognizeText(in: image)
        XCTAssertEqual(text, ["Hello"])
    }

    func testWarmUpStartsOnceAndOnlyWhenTheServiceIsOnWithFullAccess() async throws {
        let warmUp = PhotosService.WarmUp()
        let runs = Recorder()
        XCTAssertNil(warmUp.startIfNeeded(isServiceOn: false, hasFullAccess: true) { runs.record(1) })
        XCTAssertNil(warmUp.startIfNeeded(isServiceOn: true, hasFullAccess: false) { runs.record(2) })

        let task = try XCTUnwrap(warmUp.startIfNeeded(isServiceOn: true, hasFullAccess: true) { runs.record(3) })
        XCTAssertNil(warmUp.startIfNeeded(isServiceOn: true, hasFullAccess: true) { runs.record(4) })
        await task.value
        XCTAssertEqual(runs.recorded, [3])
    }

    // MARK: - Picker

    func testPickDefaults() throws {
        let request = try PhotosService.pickRequest(from: [:])
        XCTAssertEqual(request, PhotosService.PickRequest(query: nil, limit: 1, mediaType: nil))
    }

    func testPickArguments() throws {
        let request = try PhotosService.pickRequest(from: [
            "query": "  dog on a beach ",
            "limit": .double(3),
            "mediaType": "video",
        ])
        XCTAssertEqual(request, PhotosService.PickRequest(query: "dog on a beach", limit: 3, mediaType: .video))
    }

    func testInvalidPickArgumentsAreErrors() {
        let invalid: [[String: Value]] = [
            ["query": "  "],
            ["query": 1],
            ["limit": 0],
            ["limit": -2],
            ["limit": .double(1.5)],
            ["limit": "2"],
            ["mediaType": "audio"],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.pickRequest(from: arguments), "\(arguments)")
        }
    }

    func testPickerTitleNamesTheClientAndTheRequest() {
        typealias Request = PhotosService.PickRequest
        XCTAssertEqual(
            PhotosService.pickerTitle(for: Request(query: "dog on a beach"), clientName: "Claude"),
            "Claude asks for a photo or video: dog on a beach"
        )
        XCTAssertEqual(
            PhotosService.pickerTitle(for: Request(mediaType: .photo), clientName: "Claude"),
            "Claude asks for a photo"
        )
        XCTAssertEqual(
            PhotosService.pickerTitle(for: Request(limit: 4, mediaType: .video), clientName: " "),
            "A client asks for up to 4 videos"
        )
        XCTAssertEqual(
            PhotosService.pickerTitle(for: Request(query: "receipts", limit: 2), clientName: nil),
            "A client asks for up to 2 photos or videos: receipts"
        )
    }

    /// A client chooses its name, so the picker cleans it as the approval dialog does.
    func testPickerCleansTheClientName() {
        XCTAssertEqual(
            PhotosService.pickerTitle(
                for: PhotosService.PickRequest(mediaType: .photo),
                clientName: " Claude\n\u{202E}Desktop\u{0007} "
            ),
            "Claude Desktop asks for a photo"
        )
        XCTAssertEqual(PhotosService.pickerAsker(clientName: "Claude\nDesktop"), "Claude Desktop")
        XCTAssertEqual(
            PhotosService.pickerAsker(clientName: String(repeating: "a", count: 500)),
            ClientName.sanitized(String(repeating: "a", count: 500))
        )
        for unnamed in [nil, "", " \n", "\u{200B}\u{202E}"] {
            XCTAssertEqual(PhotosService.pickerAsker(clientName: unnamed), "A client")
        }
    }

    func testCancelledPickIsAnEmptyList() {
        let list = PhotosService.pickedList(.cancelled) { _ in
            XCTFail("A cancelled pick looks up no items")
            return [:]
        }
        XCTAssertEqual(list.objectValue?["@type"], "ItemList")
        XCTAssertEqual(list.objectValue?["numberOfItems"], 0)
        let empty: Value = .array([])
        XCTAssertEqual(list.objectValue?["itemListElement"], empty)
        XCTAssertEqual(list.objectValue?["cancelled"], true)
        XCTAssertNil(list.objectValue?["description"])
    }

    func testPickedItemsKeepTheOrderChosen() {
        var requested: [String] = []
        let list = PhotosService.pickedList(.picked(["C", "A", "B"])) { ids in
            requested = ids
            var values: [String: Value] = [:]
            for id in ids {
                let value: Value = .object(["@id": .string(id)])
                values[id] = value
            }
            return values
        }
        XCTAssertEqual(requested, ["C", "A", "B"])
        XCTAssertEqual(list.objectValue?["numberOfItems"], 3)
        let expected: Value = .array([
            .object(["@id": .string("C")]),
            .object(["@id": .string("A")]),
            .object(["@id": .string("B")]),
        ])
        XCTAssertEqual(list.objectValue?["itemListElement"], expected)
        XCTAssertEqual(list.objectValue?["cancelled"], false)
        XCTAssertNil(list.objectValue?["description"])
    }

    func testHiddenMissingAndUnidentifiedPicksAreLeftOut() {
        let list = PhotosService.pickedList(.picked(["A", nil, "Hidden", "B"])) { ids in
            XCTAssertEqual(ids, ["A", "Hidden", "B"])
            let values: [String: Value] = [
                "A": .object(["@id": .string("A")]),
                "B": .object(["@id": .string("B")]),
            ]
            return values
        }
        XCTAssertEqual(list.objectValue?["numberOfItems"], 2)
        let expected: Value = .array([
            .object(["@id": .string("A")]),
            .object(["@id": .string("B")]),
        ])
        XCTAssertEqual(list.objectValue?["itemListElement"], expected)
        XCTAssertEqual(list.objectValue?["cancelled"], false)
        XCTAssertEqual(
            list.objectValue?["description"]?.stringValue,
            "2 chosen items are hidden or no longer in the library, so they are left out."
        )
    }

    func testPickerErrorsSayWhatHappened() {
        let open = PhotosService.PhotosError.pickerOpen.localizedDescription
        XCTAssertTrue(open.contains("already open"), open)
        let timedOut = PhotosService.PhotosError.pickerTimedOut(.seconds(55)).localizedDescription
        XCTAssertTrue(timedOut.contains("did not choose"), timedOut)
        XCTAssertTrue(timedOut.contains("55 seconds"), timedOut)
    }

    // MARK: - Encoding

    func testJPEGHasNoLocation() throws {
        let image = try PhotosService.sRGBImage(noiseImage(width: 64, height: 48, seed: 1))
        let data = try PhotosService.jpegData(image, quality: 0.8)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 64)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 48)
    }

    func testContactSheetFitsTheSizeLimit() throws {
        var thumbnails: [CGImage?] = []
        for index in 0 ..< 30 {
            let seed: UInt64 = UInt64(index + 1)
            thumbnails.append(index == 7 ? nil : noiseImage(width: 240, height: 180, seed: seed))
        }
        let sheet = try PhotosService.ContactSheet.render(thumbnails)
        XCTAssertEqual(PhotosService.ContactSheet.columns(for: 30), 6)
        XCTAssertEqual(sheet.width, 6 * (240 + 8) + 8)
        XCTAssertEqual(sheet.height, 5 * (34 + 240 + 8) + 8)
        let data = try PhotosService.ContactSheet.jpegData(sheet)
        XCTAssertLessThanOrEqual(data.count, 700_000)
        XCTAssertLessThan(data.base64EncodedString().utf8.count, 1_000_000)
    }

    func testRenderedJPEGDropsTheSourcePhotosLocation() throws {
        // A source JPEG with GPS, Exif, and TIFF metadata, as a camera writes.
        let sourceData = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(sourceData as CFMutableData, "public.jpeg" as CFString, 1, nil)
        )
        let metadata: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 45.5152,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.6784,
                kCGImagePropertyGPSLongitudeRef: "W",
            ],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
        ]
        CGImageDestinationAddImage(destination, noiseImage(width: 64, height: 48, seed: 2), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let source = try XCTUnwrap(CGImageSourceCreateWithData(sourceData as CFData, nil))
        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        XCTAssertNotNil(sourceProperties?[kCGImagePropertyGPSDictionary], "The source must have a location")
        let sourceImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))

        let data = try PhotosService.jpegData(PhotosService.sRGBImage(sourceImage), quality: 0.8)
        let rendered = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(rendered, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal])
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertNil(tiff?[kCGImagePropertyTIFFModel])
    }

    // MARK: - Reference files

    private func makeReferenceFiles() throws -> PhotosService.ReferenceFiles {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotosTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return PhotosService.ReferenceFiles(root: root)
    }

    func testReferenceFileIsWrittenForAnOpenConnection() throws {
        let files = try makeReferenceFiles()
        let connection = UUID()
        let url = try files.write(Data("jpeg".utf8), pathExtension: "jpg", for: connection)
        XCTAssertEqual(try Data(contentsOf: url), Data("jpeg".utf8))
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, connection.uuidString)
        XCTAssertEqual(url.pathExtension, "jpg")

        files.close(connection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory(for: connection).path))
    }

    func testWriteForAClosedConnectionIsRefused() throws {
        let files = try makeReferenceFiles()
        let connection = UUID()
        files.close(connection)
        XCTAssertThrowsError(try files.write(Data("jpeg".utf8), pathExtension: "jpg", for: connection))
        XCTAssertThrowsError(try files.create(pathExtension: "heic", for: connection))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory(for: connection).path))
    }

    func testStreamedFileFinishedAfterTheCloseIsRemoved() throws {
        let files = try makeReferenceFiles()
        let connection = UUID()
        let other = UUID()
        let url = try files.create(pathExtension: "heic", for: connection)
        let otherURL = try files.create(pathExtension: "heic", for: other)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("part one".utf8))

        // The connection closes while the data is still arriving.
        files.close(connection)
        try handle.write(contentsOf: Data("part two".utf8))
        try handle.close()

        XCTAssertThrowsError(try files.finish(url, for: connection)) { error in
            XCTAssertTrue(error.localizedDescription.contains("closed"), error.localizedDescription)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory(for: connection).path))

        XCTAssertNoThrow(try files.finish(otherURL, for: other))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherURL.path))
    }

    func testDiscardAndRemoveAllRemoveFiles() throws {
        let files = try makeReferenceFiles()
        let url = try files.create(pathExtension: "heic", for: nil)
        files.discard(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        _ = try files.write(Data([1]), pathExtension: "jpg", for: nil)
        _ = try files.write(Data([2]), pathExtension: "jpg", for: UUID())
        files.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.root.path))
    }

    // MARK: - PhotoKit requests

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int32] = []

        func record(_ value: Int32) {
            lock.withLock { values.append(value) }
        }

        var recorded: [Int32] {
            lock.withLock { values }
        }
    }

    func testResultBeforeTheContinuationIsDeliveredThenReleased() async throws {
        let pending = PhotosService.PendingRequest<Int>()
        pending.finish(.success(7))
        XCTAssertTrue(pending.holdsResult)
        let value = try await withCheckedThrowingContinuation { pending.setContinuation($0) }
        XCTAssertEqual(value, 7)
        XCTAssertFalse(pending.holdsResult)
    }

    func testSynchronousAndDuplicateCallbacksDeliverTheFirstResult() async throws {
        let cancelled = Recorder()
        let value: Int = try await PhotosService.withPhotoKitRequest(
            id: "A",
            start: { finish in
                finish(.success(1))
                finish(.success(2))
                finish(.failure(CancellationError()))
                return 9
            },
            cancel: { cancelled.record($0) }
        )
        XCTAssertEqual(value, 1)
        XCTAssertEqual(cancelled.recorded, [])
    }

    func testCancellationBeforeTheRequestIDCancelsTheRequestWhenTheIDArrives() {
        let pending = PhotosService.PendingRequest<Int>()
        let cancelled = Recorder()
        pending.finish(.failure(CancellationError()), cancelsRequest: true)
        pending.setRequestID(5, cancel: { cancelled.record($0) })
        XCTAssertEqual(cancelled.recorded, [5])

        let finishedNormally = PhotosService.PendingRequest<Int>()
        finishedNormally.finish(.success(1))
        finishedNormally.setRequestID(6, cancel: { cancelled.record($0) })
        XCTAssertEqual(cancelled.recorded, [5])
    }

    func testFinishCancelsAndReleasesTheTimeoutTask() async {
        let pending = PhotosService.PendingRequest<Int>()
        let timeout = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(60))
        }
        pending.setTimeoutTask(timeout)
        XCTAssertTrue(pending.holdsTimeoutTask)
        pending.finish(.success(1))
        XCTAssertFalse(pending.holdsTimeoutTask)
        XCTAssertTrue(timeout.isCancelled)

        let late = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(60))
        }
        pending.setTimeoutTask(late)
        XCTAssertTrue(late.isCancelled)
        XCTAssertFalse(pending.holdsTimeoutTask)
    }

    func testTimeoutCancelsTheRequest() async {
        let cancelled = Recorder()
        do {
            let _: Int = try await PhotosService.withPhotoKitRequest(
                id: "A/L0/001",
                timeout: .milliseconds(50),
                start: { _ in 3 },
                cancel: { cancelled.record($0) }
            )
            XCTFail("The request should time out")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("in time"), error.localizedDescription)
        }
        XCTAssertEqual(cancelled.recorded, [3])
    }

    func testTaskCancellationCancelsTheRequest() async {
        let cancelled = Recorder()
        let started = expectation(description: "started")
        let task = Task {
            let _: Int = try await PhotosService.withPhotoKitRequest(
                id: "A",
                start: { _ in
                    started.fulfill()
                    return 4
                },
                cancel: { cancelled.record($0) }
            )
        }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            try await task.value
            XCTFail("The request should be cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(cancelled.recorded, [4])
    }

    // MARK: - Saving

    private typealias SaveFormat = PhotosService.SaveFormat

    /// An ISO base media file's `ftyp` box with these brands, followed by padding.
    private func ftyp(_ major: String, _ compatible: [String]) -> Data {
        let size = 16 + 4 * compatible.count
        var data = Data([0, 0, 0, UInt8(size)])
        data.append(contentsOf: Array("ftyp".utf8) + Array(major.utf8) + [0, 0, 0, 0])
        for brand in compatible { data.append(contentsOf: Array(brand.utf8)) }
        data.append(Data(count: 32))
        return data
    }

    func testDetectsImagesFromEncodedData() throws {
        let image = noiseImage(width: 8, height: 8, seed: 1)
        XCTAssertEqual(SaveFormat.detect(try PhotosService.jpegData(image, quality: 0.8)), .jpeg)
        for (type, format) in [
            ("public.png", SaveFormat.png), ("com.compuserve.gif", .gif), ("public.tiff", .tiff),
            ("public.heic", .heic),
        ] {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                // HEIC encoding needs hardware that a virtual machine may not have.
                XCTAssertEqual(type, "public.heic")
                continue
            }
            XCTAssertEqual(SaveFormat.detect(data as Data), format, type)
        }
    }

    func testDetectsVideosAndHEIFFromBrands() {
        XCTAssertEqual(SaveFormat.detect(ftyp("qt  ", ["qt  "])), .mov)
        XCTAssertEqual(SaveFormat.detect(ftyp("isom", ["isom", "iso2", "avc1", "mp41"])), .mp4)
        XCTAssertEqual(SaveFormat.detect(ftyp("mp42", ["mp42", "isom"])), .mp4)
        XCTAssertEqual(SaveFormat.detect(ftyp("M4V ", ["M4V ", "M4A ", "mp42", "isom"])), .m4v)
        XCTAssertEqual(SaveFormat.detect(ftyp("heic", ["mif1", "heic"])), .heic)
        XCTAssertEqual(SaveFormat.detect(ftyp("mif1", ["mif1", "heic"])), .heic)
        XCTAssertEqual(SaveFormat.detect(ftyp("mif1", ["mif1"])), .heif)
        // A brand that no supported type has, with a compatible one that names the type.
        XCTAssertEqual(SaveFormat.detect(ftyp("XYZ1", ["qt  "])), .mov)
    }

    func testDetectsQuickTimeMoviesWithoutAFileTypeAtom() {
        for atom in ["moov", "mdat", "wide", "free"] {
            var data = Data([0, 0, 0, 8])
            data.append(contentsOf: Array(atom.utf8))
            data.append(Data(count: 32))
            XCTAssertEqual(SaveFormat.detect(data), .mov, atom)
        }
    }

    func testRefusesOtherTypes() {
        XCTAssertNil(SaveFormat.detect(Data()))
        XCTAssertNil(SaveFormat.detect(Data("%PDF-1.7\n".utf8)))
        XCTAssertNil(SaveFormat.detect(Data("hello, world".utf8)))
        XCTAssertNil(SaveFormat.detect(Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)))
        XCTAssertNil(SaveFormat.detect(ftyp("avif", ["avif", "mif1", "miaf"])))
        XCTAssertNil(SaveFormat.detect(ftyp("mif1", ["mif1", "avif"])))
        XCTAssertNil(SaveFormat.detect(ftyp("M4A ", ["M4A ", "mp42", "isom"])))
        XCTAssertNil(SaveFormat.detect(ftyp("crx ", ["crx "])))
        // A JPEG's first two bytes alone are not enough.
        XCTAssertNil(SaveFormat.detect(Data([0xFF, 0xD8])))
    }

    func testOriginalFilenameMatchesTheContent() {
        XCTAssertNil(PhotosService.originalFilename(nil, format: .jpeg))
        XCTAssertEqual(PhotosService.originalFilename("beach.JPEG", format: .jpeg), "beach.JPEG")
        XCTAssertEqual(PhotosService.originalFilename("beach.jpg", format: .jpeg), "beach.jpg")
        XCTAssertEqual(PhotosService.originalFilename("beach.png", format: .jpeg), "beach.jpg")
        XCTAssertEqual(PhotosService.originalFilename("beach", format: .heic), "beach.heic")
        XCTAssertEqual(PhotosService.originalFilename("clip.mp4", format: .mov), "clip.mov")
    }

    func testSaveArguments() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let request = try PhotosService.saveRequest(from: [
            "data": .string(png.base64EncodedString()),
            "filename": "  chart.png ",
            "dateCreated": "2026-06-01T12:30:00Z",
            "location": ["latitude": 37.33, "longitude": .int(-122)],
        ])
        XCTAssertEqual(request.source, .data(png))
        XCTAssertEqual(request.filename, "chart.png")
        XCTAssertEqual(request.creationDate, Date(timeIntervalSince1970: 1_780_317_000))
        XCTAssertEqual(request.location, PhotosService.Coordinate(latitude: 37.33, longitude: -122))

        let fromURL = try PhotosService.saveRequest(from: [
            "data": .string("data:image/png;base64,\(png.base64EncodedString())")
        ])
        XCTAssertEqual(fromURL.source, .data(png))

        let fromPath = try PhotosService.saveRequest(from: ["path": "Downloads/sunset.heic"])
        XCTAssertEqual(fromPath, PhotosService.SaveRequest(source: .path("Downloads/sunset.heic")))
    }

    /// Arguments decoded from JSON text by the MCP SDK, as a client's tool call arrives.
    private func decodedArguments(_ json: String) throws -> [String: Value] {
        try JSONDecoder().decode([String: Value].self, from: Data(json.utf8))
    }

    func testSaveArgumentsDecodedFromJSONAcceptDataURLsAndBase64() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let base64 = png.base64EncodedString()
        let inputs = [
            "data:image/png;base64,\(base64)",
            "data:image/png;charset=utf-8;base64,\(base64)",
            "data:image/png;name=a.png;base64,\(base64)",
            "data:;base64,\(base64)",
            base64,
        ]
        for input in inputs {
            let arguments = try decodedArguments(#"{"data": "\#(input)"}"#)
            let request = try PhotosService.saveRequest(from: arguments)
            XCTAssertEqual(request.source, .data(png), input)
        }
        // The SDK turns a valid data URL into data, so the tool must take both kinds of value.
        let decoded = try decodedArguments(#"{"data": "data:image/png;base64,\#(base64)"}"#)
        XCTAssertEqual(decoded["data"]?.dataValue?.1, png)
    }

    func testSaveArgumentsDecodedFromJSONApplyTheSameChecks() throws {
        let empty = try decodedArguments(#"{"data": "data:image/png;base64,"}"#)
        XCTAssertThrowsError(try PhotosService.saveRequest(from: empty)) { error in
            XCTAssertTrue("\(error)".contains("data must be the file's content in base64"), "\(error)")
        }

        let over = Data(count: maxSaveDataBytes + 1).base64EncodedString()
        for input in ["data:image/png;base64,\(over)", over] {
            let arguments = try decodedArguments(#"{"data": "\#(input)"}"#)
            XCTAssertThrowsError(try PhotosService.saveRequest(from: arguments)) { error in
                XCTAssertTrue("\(error)".contains("\(maxSaveDataBytes + 1) bytes"), "\(error)")
            }
        }

        let both = try decodedArguments(#"{"data": "data:image/png;base64,iVBORw0KGgo=", "path": "Shared/a.png"}"#)
        XCTAssertThrowsError(try PhotosService.saveRequest(from: both))
        let number = try decodedArguments(#"{"data": 1}"#)
        XCTAssertThrowsError(try PhotosService.saveRequest(from: number))
    }

    func testInvalidSaveArgumentsAreErrors() {
        let data = Value.string(Data([0xFF, 0xD8, 0xFF]).base64EncodedString())
        let invalid: [[String: Value]] = [
            [:],
            ["data": data, "path": "Downloads/a.jpg"],
            ["data": ""],
            ["data": "data:image/png,plain"],
            ["path": ""],
            ["data": .int(1)],
            ["data": data, "filename": "a/b.jpg"],
            ["data": data, "filename": " "],
            ["data": data, "dateCreated": "yesterday"],
            ["data": data, "location": ["latitude": 91, "longitude": 0]],
            ["data": data, "location": ["latitude": 0]],
            ["data": data, "location": ["latitude": 0, "longitude": 0, "radius": 5]],
        ]
        for arguments in invalid {
            XCTAssertThrowsError(try PhotosService.saveRequest(from: arguments), "\(arguments)")
        }
    }

    func testBase64AllowsWhitespaceButNoOtherCharacters() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(try PhotosService.saveData(fromBase64: "iVBORw0KGgo="), png)
        XCTAssertEqual(try PhotosService.saveData(fromBase64: " iVBO\r\nRw0K\tGgo=\n"), png)
        XCTAssertEqual(try PhotosService.saveData(fromBase64: "data:image/png;base64,iVBORw0K\nGgo="), png)
        for text in ["iVB!ORw0KGgo=", "iVBORw0KGgo=.", "data:image/png;base64,iVB*ORw0KGgo=", "iVBORw0KGgo"] {
            XCTAssertThrowsError(try PhotosService.saveData(fromBase64: text), text)
        }
    }

    func testDataOverTheLimitIsRefusedWithAClearError() throws {
        let atLimit = Data(count: maxSaveDataBytes)
        XCTAssertEqual(try PhotosService.saveData(fromBase64: atLimit.base64EncodedString()).count, maxSaveDataBytes)
        let over = Data(count: maxSaveDataBytes + 1).base64EncodedString()
        XCTAssertThrowsError(try PhotosService.saveData(fromBase64: over)) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("\(maxSaveDataBytes + 1) bytes"), message)
            XCTAssertTrue(message.contains("path"), message)
        }
        // The largest data, in base64, fits in one message that imcp-server accepts (10 MiB).
        XCTAssertLessThan((maxSaveDataBytes + 2) / 3 * 4, 10 * 1024 * 1024 - 64 * 1024)
    }

    private struct SaveFolders: FilesRootProviding {
        var access: FilesAccess
        func statuses() -> [FilesRootStatus] {
            access.roots.map { FilesRootStatus(name: $0.name, path: $0.url.path, state: .available) }
        }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T { try body(access) }
    }

    /// A temporary shared folder named `Shared`, a staging folder, and a folder outside both.
    private func saveFixture() throws -> (shared: URL, staging: URL, outside: URL, folders: SaveFolders) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("imcp-photos-save-tests-\(UUID().uuidString)")
        let root = URL(fileURLWithPath: try XCTUnwrap(FilesAccess.realPath(createFolder(base).path)))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let shared = try createFolder(root.appendingPathComponent("Shared"))
        let outside = try createFolder(root.appendingPathComponent("Outside"))
        let folders = SaveFolders(access: FilesAccess(roots: [FilesRoot(name: "Shared", url: shared)]))
        return (shared, root.appendingPathComponent("Staging"), outside, folders)
    }

    @discardableResult
    private func createFolder(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func stagedFiles(_ staging: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
    }

    func testStagingDataKeepsTheBytesAndNamesTheType() throws {
        let fixture = try saveFixture()
        let jpeg = try PhotosService.jpegData(noiseImage(width: 16, height: 16, seed: 2), quality: 0.8)
        let staged = try PhotosService.stage(
            .data(jpeg),
            in: fixture.staging,
            files: fixture.folders,
            isFilesServiceOn: false
        )
        XCTAssertEqual(staged.format, .jpeg)
        XCTAssertEqual(staged.size, jpeg.count)
        XCTAssertNil(staged.sourceName)
        XCTAssertEqual(staged.url.pathExtension, "jpg")
        XCTAssertEqual(try Data(contentsOf: staged.url), jpeg)
        PhotosService.removeStagedFile(staged.url)
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    func testStagingAPathCopiesTheFileUnchanged() throws {
        let fixture = try saveFixture()
        // Larger than one chunk of the copy, with a name whose extension doesn't match.
        var movie = ftyp("qt  ", ["qt  "])
        movie.append(Data((0 ..< 1_500_000).map { UInt8(truncatingIfNeeded: $0) }))
        try createFolder(fixture.shared.appendingPathComponent("Clips"))
        try movie.write(to: fixture.shared.appendingPathComponent("Clips/clip.mp4"))

        let staged = try PhotosService.stage(
            .path("Shared/Clips/clip.mp4"),
            in: fixture.staging,
            files: fixture.folders,
            isFilesServiceOn: true
        )
        defer { PhotosService.removeStagedFile(staged.url) }
        XCTAssertEqual(staged.format, .mov)
        XCTAssertEqual(staged.size, movie.count)
        XCTAssertEqual(staged.sourceName, "clip.mp4")
        XCTAssertEqual(staged.url.pathExtension, "mov")
        XCTAssertEqual(try Data(contentsOf: staged.url), movie)
        XCTAssertEqual(PhotosService.originalFilename(staged.sourceName, format: staged.format), "clip.mov")
    }

    func testStagingAPathNeedsTheFilesServiceAndASharedFolder() throws {
        let fixture = try saveFixture()
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: fixture.shared.appendingPathComponent("a.jpg"))

        XCTAssertThrowsError(
            try PhotosService.stage(
                .path("Shared/a.jpg"),
                in: fixture.staging,
                files: fixture.folders,
                isFilesServiceOn: false
            )
        ) { error in
            XCTAssertTrue("\(error)".contains("Files service is off"), "\(error)")
        }
        XCTAssertThrowsError(
            try PhotosService.stage(
                .path("Shared/a.jpg"),
                in: fixture.staging,
                files: SaveFolders(access: FilesAccess(roots: [])),
                isFilesServiceOn: true
            )
        ) { error in
            XCTAssertTrue("\(error)".contains("no shared folder"), "\(error)")
        }
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    func testStagingAPathFollowsTheFilesRules() throws {
        let fixture = try saveFixture()
        let secret = fixture.outside.appendingPathComponent("secret.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: secret)
        try FileManager.default.createSymbolicLink(
            at: fixture.shared.appendingPathComponent("link.jpg"),
            withDestinationURL: secret
        )
        try createFolder(fixture.shared.appendingPathComponent("Folder"))

        let refused: [(String, FilesError)] = [
            ("Shared/link.jpg", .escapesFolder("Shared/link.jpg")),
            ("Shared/../Outside/secret.jpg", .invalidPath("")),
            ("Other/a.jpg", .unknownFolder("Other", available: ["Shared"])),
            ("Shared/missing.jpg", .notFound("Shared/missing.jpg")),
            ("Shared/Folder", .notAFile("Shared/Folder")),
            ("Shared", .notAFile("Shared")),
        ]
        for (path, expected) in refused {
            XCTAssertThrowsError(
                try PhotosService.stage(
                    .path(path),
                    in: fixture.staging,
                    files: fixture.folders,
                    isFilesServiceOn: true
                ),
                path
            ) { error in
                guard let error = error as? FilesError else {
                    return XCTFail("\(path): \(error)")
                }
                if case .invalidPath = expected, case .invalidPath = error { return }
                XCTAssertEqual(error, expected, path)
            }
        }
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    func testStagingRefusesAnUnsupportedTypeAndLeavesNoCopy() throws {
        let fixture = try saveFixture()
        try Data("%PDF-1.7\n".utf8).write(to: fixture.shared.appendingPathComponent("photo.jpg"))
        for source in [PhotosService.SaveRequest.Source.path("Shared/photo.jpg"), .data(Data("%PDF-1.7\n".utf8))] {
            XCTAssertThrowsError(
                try PhotosService.stage(source, in: fixture.staging, files: fixture.folders, isFilesServiceOn: true)
            ) { error in
                XCTAssertTrue("\(error)".contains("not a type that photos_save saves"), "\(error)")
            }
        }
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    /// Shared folders whose access waits until the test lets it go on,
    /// so that the test can cancel a call while its copy is running.
    private final class GatedFolders: FilesRootProviding, @unchecked Sendable {
        let access: FilesAccess
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        /// Whether the task that copies saw the cancellation when the folders opened.
        private(set) var copySawCancellation = false

        init(access: FilesAccess) { self.access = access }

        func statuses() -> [FilesRootStatus] { [] }
        func withAccess<T>(_ body: (FilesAccess) throws -> T) throws -> T {
            entered.signal()
            proceed.wait()
            copySawCancellation = Task.isCancelled
            return try body(access)
        }

        func waitUntilEntered() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    self.entered.wait()
                    continuation.resume()
                }
            }
        }
    }

    /// Records whether the step that changes the library ran.
    private final class SubmitRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [PhotosService.StagedFile] = []
        func record(_ file: PhotosService.StagedFile) { lock.withLock { files.append(file) } }
        var recorded: [PhotosService.StagedFile] { lock.withLock { files } }
    }

    func testCancellingDuringTheCopyRemovesTheFileAndSubmitsNothing() async throws {
        let fixture = try saveFixture()
        var movie = ftyp("qt  ", ["qt  "])
        movie.append(Data(count: 3_000_000))
        try movie.write(to: fixture.shared.appendingPathComponent("clip.mov"))
        let folders = GatedFolders(access: fixture.folders.access)
        let recorder = SubmitRecorder()
        let staging = fixture.staging

        let call = Task {
            try await PhotosService.withStagedFile(
                .path("Shared/clip.mov"),
                in: staging,
                files: folders,
                isFilesServiceOn: true,
                areWritesEnabled: { true }
            ) { file in
                recorder.record(file)
            }
        }
        await folders.waitUntilEntered()
        call.cancel()
        folders.proceed.signal()

        do {
            try await call.value
            XCTFail("A cancelled call submitted the change")
        } catch is CancellationError {}
        XCTAssertTrue(folders.copySawCancellation, "The cancellation didn't reach the copy")
        XCTAssertTrue(recorder.recorded.isEmpty)
        XCTAssertEqual(stagedFiles(staging), [])
    }

    func testACancelledCopyStopsBetweenPartsAndRemovesTheFile() throws {
        let fixture = try saveFixture()
        var movie = ftyp("qt  ", ["qt  "])
        movie.append(Data(count: 3_000_000))
        try movie.write(to: fixture.shared.appendingPathComponent("clip.mov"))
        var checks = 0
        XCTAssertThrowsError(
            try PhotosService.stage(
                .path("Shared/clip.mov"),
                in: fixture.staging,
                files: fixture.folders,
                isFilesServiceOn: true,
                isCancelled: {
                    checks += 1
                    return checks > 1
                }
            )
        ) { error in
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        // The copy wrote one part, then stopped at the next check.
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    /// A call cancelled before a copy of `data`, which doesn't check for cancellation,
    /// still makes the copy, so only the check right before the submit stops the change.
    func testACallCancelledBeforeTheSubmitRemovesTheFileAndSubmitsNothing() async throws {
        let fixture = try saveFixture()
        let recorder = SubmitRecorder()
        let staging = fixture.staging
        let folders = fixture.folders

        let call = Task {
            // Wait until the test cancels the call, so that the whole copy runs cancelled.
            try? await Task.sleep(for: .seconds(60))
            try await PhotosService.withStagedFile(
                .data(Data([0xFF, 0xD8, 0xFF, 0xE0])),
                in: staging,
                files: folders,
                isFilesServiceOn: false,
                areWritesEnabled: { true }
            ) { file in
                recorder.record(file)
            }
        }
        call.cancel()

        do {
            try await call.value
            XCTFail("A cancelled call submitted the change")
        } catch is CancellationError {}
        XCTAssertTrue(recorder.recorded.isEmpty)
        // The staging folder exists only once a copy was made.
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path), "The copy was never made")
        XCTAssertEqual(stagedFiles(staging), [])
    }

    /// The value of "Allow tools that make changes", which a test changes while a copy runs.
    private final class WritesSetting: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = true
        var isEnabled: Bool {
            get { lock.withLock { enabled } }
            set { lock.withLock { enabled = newValue } }
        }
    }

    func testTurningWritesOffDuringTheCopySubmitsNothing() async throws {
        let fixture = try saveFixture()
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: fixture.shared.appendingPathComponent("a.jpg"))
        let folders = GatedFolders(access: fixture.folders.access)
        let setting = WritesSetting()
        let recorder = SubmitRecorder()
        let staging = fixture.staging

        let call = Task {
            try await PhotosService.withStagedFile(
                .path("Shared/a.jpg"),
                in: staging,
                files: folders,
                isFilesServiceOn: true,
                areWritesEnabled: { setting.isEnabled }
            ) { file in
                recorder.record(file)
            }
        }
        // The setting is on when the call starts, and goes off while the copy waits.
        await folders.waitUntilEntered()
        setting.isEnabled = false
        folders.proceed.signal()

        do {
            try await call.value
            XCTFail("The change was submitted while writes were off")
        } catch let error as WritesDisabledError {
            XCTAssertEqual(error.tool, "photos_save")
        }
        XCTAssertTrue(recorder.recorded.isEmpty)
        XCTAssertEqual(stagedFiles(staging), [])
    }

    func testTheCopyIsRemovedAfterASubmitThatSucceedsOrFails() async throws {
        let fixture = try saveFixture()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let size = try await PhotosService.withStagedFile(
            .data(jpeg),
            in: fixture.staging,
            files: fixture.folders,
            isFilesServiceOn: false,
            areWritesEnabled: { true }
        ) { file in
            XCTAssertEqual(try Data(contentsOf: file.url), jpeg)
            return file.size
        }
        XCTAssertEqual(size, jpeg.count)
        XCTAssertEqual(stagedFiles(fixture.staging), [])

        struct Refused: Error {}
        do {
            try await PhotosService.withStagedFile(
                .data(jpeg),
                in: fixture.staging,
                files: fixture.folders,
                isFilesServiceOn: false,
                areWritesEnabled: { true }
            ) { _ in throw Refused() }
            XCTFail("The submit error was lost")
        } catch is Refused {}
        XCTAssertEqual(stagedFiles(fixture.staging), [])
    }

    func testSaveResultWithoutAnIdentifierIsASuccessThatPointsToPhotosFetch() throws {
        let file = PhotosService.StagedFile(
            url: URL(fileURLWithPath: "/tmp/x.mov"),
            format: .mov,
            size: 1234,
            sourceName: "clip.mov"
        )
        let result = try XCTUnwrap(
            PhotosService.saveResult(item: nil, id: nil, file: file, filename: "clip.mov").objectValue
        )
        XCTAssertNil(result["@id"])
        XCTAssertEqual(result["@type"], "VideoObject")
        XCTAssertEqual(result["contentSize"], .int(1234))
        XCTAssertEqual(result["encodingFormat"], "video/quicktime")
        XCTAssertEqual(result["name"], "clip.mov")
        let description = try XCTUnwrap(result["description"]?.stringValue)
        XCTAssertTrue(description.contains("was saved"), description)
        XCTAssertTrue(description.contains("photos_fetch"), description)
    }

    func testSaveResultKeepsTheFetchedItemAndItsIdentifier() throws {
        let file = PhotosService.StagedFile(url: URL(fileURLWithPath: "/tmp/x.jpg"), format: .jpeg, size: 10)
        let item: [String: Value] = [
            "@type": "ImageObject", "@id": "ABC/L0/001", "encodingFormat": "image/jpeg", "width": 4032,
        ]
        let result = try XCTUnwrap(
            PhotosService.saveResult(item: item, id: "ABC/L0/001", file: file, filename: nil).objectValue
        )
        // Only the fetched item has a width.
        XCTAssertEqual(result["width"], .int(4032))
        XCTAssertEqual(result["@id"], "ABC/L0/001")
        XCTAssertEqual(result["@context"], "https://schema.org")
        XCTAssertEqual(result["contentSize"], .int(10))
        XCTAssertNil(result["description"])

        // An item that could not be fetched still has its identifier.
        let unfetched = try XCTUnwrap(
            PhotosService.saveResult(item: nil, id: "ABC/L0/001", file: file, filename: nil).objectValue
        )
        XCTAssertEqual(unfetched["@id"], "ABC/L0/001")
        XCTAssertEqual(unfetched["@type"], "ImageObject")
    }

    func testSaveIsAWriteToolThatStartsOff() throws {
        let suite = "imcp-photos-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = PhotosService.shared

        XCTAssertFalse(service.writesEnabledByDefault)
        XCTAssertEqual(service.writeToolNames, ["photos_save"])
        let tool = try XCTUnwrap(service.tools.first { $0.name == "photos_save" })
        XCTAssertEqual(tool.annotations.readOnlyHint, false)
        XCTAssertEqual(tool.annotations.destructiveHint, false)
        XCTAssertEqual(tool.annotations.idempotentHint, false)

        XCTAssertFalse(service.isToolListed("photos_save", defaults: defaults))
        XCTAssertTrue(service.isToolListed("photos_fetch", defaults: defaults))
        ServiceWrites.setEnabled(true, serviceID: service.serviceID, defaults: defaults)
        XCTAssertTrue(service.isToolListed("photos_save", defaults: defaults))
    }

    func testSaveIsRefusedWhileWritesAreOff() async throws {
        let suite = "imcp-photos-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let arguments: [String: Value] = ["data": .string(Data([0xFF, 0xD8, 0xFF]).base64EncodedString())]
        do {
            _ = try await PhotosService.shared.call(tool: "photos_save", with: arguments, defaults: defaults)
            XCTFail("photos_save ran while writes were off")
        } catch let error as WritesDisabledError {
            XCTAssertEqual(error.tool, "photos_save")
        }
    }

    // MARK: - Helpers

    private func asset(
        mediaType: PHAssetMediaType = .image,
        subtypes: PHAssetMediaSubtype = [],
        favorite: Bool = false,
        date: Double = 0
    ) -> [String: Any] {
        [
            "mediaType": mediaType.rawValue,
            "mediaSubtypes": subtypes.rawValue,
            "isFavorite": favorite,
            "creationDate": Date(timeIntervalSinceReferenceDate: date),
            "localIdentifier": "A/L0/001",
        ]
    }

    private func keyPaths(in predicate: NSPredicate) -> Set<String> {
        switch predicate {
        case let compound as NSCompoundPredicate:
            var keyPaths: Set<String> = []
            for case let subpredicate as NSPredicate in compound.subpredicates {
                keyPaths.formUnion(self.keyPaths(in: subpredicate))
            }
            return keyPaths
        case let comparison as NSComparisonPredicate:
            return keyPaths(in: comparison.leftExpression).union(keyPaths(in: comparison.rightExpression))
        default:
            return []
        }
    }

    private func keyPaths(in expression: NSExpression) -> Set<String> {
        switch expression.expressionType {
        case .keyPath:
            return [expression.keyPath]
        case .function:
            var keyPaths: Set<String> = []
            for argument in expression.arguments ?? [] {
                keyPaths.formUnion(self.keyPaths(in: argument))
            }
            return keyPaths
        default:
            return []
        }
    }

    /// An image of black text on a light background.
    private func signImage(_ text: String, width: Int, height: Int, fontSize: CGFloat = 160) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 0.95, alpha: 1))
        context.fill(bounds)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let string = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(string),
            CFRange(location: 0, length: 0),
            CGPath(rect: bounds.insetBy(dx: 80, dy: 80), transform: nil),
            nil
        )
        CTFrameDraw(frame, context)
        return context.makeImage()!
    }

    /// An image of random pixels, which compresses about as poorly as a photo.
    private func noiseImage(width: Int, height: Int, seed: UInt64) -> CGImage {
        var state = seed
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for index in 0 ..< width * height * 4 where index % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[index] = UInt8(truncatingIfNeeded: state >> 33)
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }
}
