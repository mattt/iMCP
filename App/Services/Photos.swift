import AppKit
import CoreLocation
import CoreText
import Foundation
import ImageIO
import OSLog
import Photos
import PhotosUI
import UniformTypeIdentifiers
import UserNotifications
import Vision

private let log = Logger.service("photos")
private let defaultLimit = 30
private let defaultAlbumLimit = 100
private let defaultMaxDimension = 1024
private let maxMaxDimension = 4096
private let maxContactSheetCount = 30
/// The most photos that one `photos_analyze` call analyzes, the same as a contact sheet shows.
private let maxAnalyzeCount = 30
/// How many photos `photos_analyze` loads and analyzes at the same time,
/// which limits the memory that decoded images use.
private let analyzeConcurrency = 4
/// How long `photos_analyze` waits for PhotoKit to provide one photo when others wait for their turn,
/// so that slow downloads from iCloud don't hold every place.
private let analyzeRequestTimeout: Duration = .seconds(10)
/// How long `photos_analyze` starts new photos for,
/// and how long it waits for PhotoKit when no photo waits for its turn.
/// Either way, Vision has time left before `analyzeDeadline`.
private let analyzeBudget: Duration = .seconds(35)
/// How long after its start a `photos_analyze` call returns, with an error for each photo that isn't finished.
/// Many clients end a tool call after 60 seconds, and would then get nothing.
private let analyzeDeadline: Duration = .seconds(50)
/// The longest edge of the image that `photos_analyze` loads.
/// Vision often can't read text in a smaller image.
/// It also gives an image other labels at another size,
/// so the size is the same whichever features the call asks for.
private let analyzeDimension = 1024
/// The most characters of text that `photos_analyze` returns for one photo,
/// so that 30 photos of documents don't make a result too large for a client.
private let maxAnalyzedTextLength = 2000
/// The most assets that one `photos_fetch` call examines for `query` and `near`,
/// so that a filter that matches few photos in a large library still returns promptly.
private let maxScannedAssets = 5000
private let requestTimeout: Duration = .seconds(60)
/// How long `photos_pick` waits for the user.
/// Many clients end a tool call after 60 seconds,
/// so the call ends first, with an error that says the user did not choose in time.
private let pickTimeout: Duration = .seconds(55)
private let jpegQuality = 0.8
/// The largest contact sheet to return, in bytes.
/// Base64 makes the result about a third larger,
/// and one client limits a tool result to about 1 MB.
private let maxContactSheetBytes = 700_000
/// The most bytes that `photos_save` takes as base64 `data`, after decoding.
/// `imcp-server` refuses a message longer than 10 MiB (`MCPStdinFrames.maximumFrameBytes`),
/// and base64 makes data about a third larger,
/// so 7 MiB of data leaves room for the rest of the message.
/// A larger file can be saved from a folder shared with the Files service.
let maxSaveDataBytes = 7 * 1024 * 1024

/// Reads photos and videos from the Photos library with PhotoKit,
/// and (when the person allows it) adds a photo or a video to it.
///
/// PhotoKit has no read-only access level, so the service asks for read and write access.
/// The one tool that changes the library, `photos_save`, only adds to it,
/// and it follows the service's "Allow tools that make changes" setting, which starts off.
/// Hidden photos are never returned.
final class PhotosService: Service {
    static let shared = PhotosService()

    /// The `UserDefaults` key of the switch that turns the Photos service on in iMCP's menu.
    /// It is off until the person turns it on.
    static let enabledKey = "photosEnabled"

    /// Saving to the library is new, so it stays off until the person turns it on.
    var writesEnabledByDefault: Bool { false }

    func activate() async throws {
        log.debug("Requesting Photos library access")
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized else {
            throw PhotosError.accessDenied
        }
        warmVisionModelsIfNeeded()
    }

    var isActivated: Bool {
        get async {
            PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
        }
    }

    var tools: [Tool] {
        Tool(
            name: "photos_albums_list",
            description: """
                List albums, shared albums, smart albums, and folders in Photos in order of name, \
                with their identifiers, kinds, parent folders, and estimated numbers of items. \
                A folder's numberOfItems is the number of albums and folders directly in it. \
                Without arguments, it lists the top level: the albums and folders that are not in a folder, \
                with the shared albums and smart albums. \
                Give a folder's @id as folder to list what is in it, \
                or give query to find albums and folders by name at every level.
                """,
            inputSchema: .object(
                properties: [
                    "folder": .string(
                        description: """
                            A folder's @id or name from photos_albums_list; \
                            the result has the albums and folders directly in it. \
                            A name matches without regard to case or diacritics.
                            """
                    ),
                    "query": .string(
                        description: """
                            Text that a name contains, without regard to case or diacritics. \
                            Without folder, it matches at every level; with folder, only directly in that folder.
                            """
                    ),
                    "kind": .array(
                        description: "List only items with one of these kinds",
                        items: .string(enum: Album.Kind.allCases.map { .string($0.rawValue) }),
                        minItems: 1
                    ),
                    "limit": .integer(
                        description: "Maximum items to return",
                        default: .int(defaultAlbumLimit),
                        minimum: 1
                    ),
                    "cursor": .string(
                        description:
                            "The nextCursor value from a previous photos_albums_list with the same arguments, to list the next page"
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Photos Albums",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.albumListRequest(from: arguments)
            try await self.requireAccess()
            let page = try Self.albumPage(of: self.albums(), for: request)
            let items = page.items.map(\.value)
            var list: [String: Value] = [
                "@context": "https://schema.org",
                "@type": "ItemList",
                "name": .string(page.folder?.name ?? "Photos Albums"),
                "numberOfItems": .int(items.count),
                "itemListElement": .array(items),
            ]
            if let nextCursor = page.nextCursor {
                list["nextCursor"] = .string(nextCursor.description)
            }
            return Value.object(list)
        }

        Tool(
            name: "photos_fetch",
            description: """
                Fetch the metadata of photos and videos in Photos, newest first by creation date. \
                Returns no image data; use photo_image_fetch or photos_contact_sheet to see photos. \
                The filters match only the album, creation date, media type, subtypes, favorite status, location, \
                and (on macOS 27 or later) the caption, keywords, and file name. \
                They do not search what a photo shows, or people, places by name, or text in images.
                """,
            inputSchema: .object(
                properties: [
                    "album": .string(
                        description: """
                            An album's @id or name from photos_albums_list. \
                            A name matches without regard to case or diacritics, \
                            and matches albums in folders too. \
                            Without album, the fetch covers the whole library.
                            """
                    ),
                    "start": .string(
                        description:
                            "Start of the creation date range (inclusive). ISO 8601 format. If timezone is omitted, local time is assumed. Date-only uses local midnight.",
                        format: .dateTime
                    ),
                    "end": .string(
                        description:
                            "End of the creation date range (exclusive). ISO 8601 format. If timezone is omitted, local time is assumed. A date-only value includes that whole day.",
                        format: .dateTime
                    ),
                    "mediaType": .string(
                        description: "Fetch only photos or only videos; both when absent",
                        enum: MediaType.allCases.map { .string($0.rawValue) }
                    ),
                    "subtypes": .array(
                        description:
                            "Fetch only items with at least one of these subtypes, such as screenshot or livePhoto",
                        items: .string(enum: Subtype.allCases.map { .string($0.rawValue) }),
                        minItems: 1
                    ),
                    "favorite": .boolean(
                        description: "When true, fetch only favorites",
                        default: false
                    ),
                    "query": .string(
                        description: """
                            Text to match in the caption, keywords, and original file name, \
                            without regard to case or diacritics. \
                            It does not match what a photo shows. Needs macOS 27 or later.
                            """
                    ),
                    "near": .object(
                        description:
                            "Fetch only items whose location is within radius meters of a coordinate; items without a location do not match",
                        properties: [
                            "latitude": .number(minimum: -90, maximum: 90),
                            "longitude": .number(minimum: -180, maximum: 180),
                            "radius": .number(description: "Radius in meters", exclusiveMinimum: 0),
                        ],
                        required: ["latitude", "longitude", "radius"],
                        additionalProperties: false
                    ),
                    "limit": .integer(
                        description: """
                            Maximum items to return. With query or near, \
                            a call examines about \(maxScannedAssets) items at most, \
                            so it can return fewer items and a nextCursor. \
                            Items with the same creation date are read together, \
                            so a call can examine more items than these numbers \
                            when many items share one creation date.
                            """,
                        default: .int(defaultLimit),
                        minimum: 1
                    ),
                    "cursor": .string(
                        description: "The nextCursor value from a previous photos_fetch, to fetch the next page"
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Fetch Photos",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.fetchRequest(from: arguments)
            if request.query != nil, !Self.canMatchQuery {
                throw PhotosError.queryNeedsMacOS27
            }
            try await self.requireAccess()
            return try self.fetch(request)
        }

        Tool(
            name: "photo_image_fetch",
            description: """
                Fetch one photo as a JPEG image, scaled to fit maxDimension, \
                without its location or other metadata. \
                For a video or a Live Photo, the image is the still frame that Photos shows.
                """,
            inputSchema: .object(
                properties: [
                    "id": .string(
                        description: "The @id of a photo, as returned by photos_fetch"
                    ),
                    "maxDimension": .integer(
                        description: "Length of the longest edge in pixels",
                        default: .int(defaultMaxDimension),
                        minimum: 1,
                        maximum: maxMaxDimension
                    ),
                    "original": .boolean(
                        description: "Use the original photo instead of the edited version",
                        default: false
                    ),
                    "output": .string(
                        description:
                            "image returns the image; reference writes the image to a file and returns its file URL",
                        default: .string(ImageOutput.image.rawValue),
                        enum: ImageOutput.allCases.map { .string($0.rawValue) }
                    ),
                    "fullSize": .boolean(
                        description: """
                            Only with output set to reference: write the image file as Photos stores it, at full size, \
                            instead of a JPEG that fits maxDimension. \
                            This file keeps its metadata, including the GPS coordinates of where the photo was taken.
                            """,
                        default: false
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Fetch Photo Image",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.imageRequest(from: arguments)
            try await self.requireAccess()
            return try await self.image(for: request)
        }

        Tool(
            name: "photos_contact_sheet",
            description: """
                Fetch one JPEG image with a grid of thumbnails of up to \(maxContactSheetCount) photos. \
                Each thumbnail has a number label above it, starting at 1, in the order of ids: \
                label N is the photo ids[N-1]. \
                A photo that cannot be loaded, such as one in iCloud while the Mac is offline, \
                shows "Not available". \
                Use it to look at several photos at once, \
                then call photo_image_fetch with the @id of a photo to see it larger.
                """,
            inputSchema: .object(
                properties: [
                    "ids": .array(
                        description: "The @id values of the photos, as returned by photos_fetch, in display order",
                        items: .string(),
                        minItems: 1,
                        maxItems: maxContactSheetCount
                    ),
                    "output": .string(
                        description:
                            "image returns the image; reference writes the image to a file and returns its file URL",
                        default: .string(ImageOutput.image.rawValue),
                        enum: ImageOutput.allCases.map { .string($0.rawValue) }
                    ),
                ],
                required: ["ids"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Fetch Photos Contact Sheet",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.contactSheetRequest(from: arguments)
            try await self.requireAccess()
            return try await self.contactSheet(for: request)
        }

        Tool(
            name: "photos_analyze",
            description: """
                Find what up to \(maxAnalyzeCount) photos show, without viewing them: \
                for each photo, in the order of ids, \
                labels such as "beach" or "document" with a confidence from 0 to 1, \
                the text in it, and the cats and dogs in it. \
                Labels come from a fixed list of English words; \
                they do not name people, places, or pets. \
                The analysis runs on the Mac with Apple's Vision framework and is not saved. \
                The text can include private information that a photo shows, such as addresses or passwords. \
                It can have mistakes or miss small print, \
                and textTruncated is true when it was cut at \(maxAnalyzedTextLength) characters. \
                For a video, only the still frame that Photos shows is analyzed. \
                A photo that cannot be loaded or analyzed has an error instead of results. \
                A photo can take long to download from iCloud, \
                and Vision can take a minute or more to prepare its models the first time that it reads text \
                or a new script; when an error says so, call again with that id.
                """,
            inputSchema: .object(
                properties: [
                    "ids": .array(
                        description: "The @id values of the photos, as returned by photos_fetch",
                        items: .string(),
                        minItems: 1,
                        maxItems: maxAnalyzeCount
                    ),
                    "features": .array(
                        description:
                            "What to find: labels, text, or animals; all three when absent. text takes longest.",
                        items: .string(enum: AnalysisFeature.allCases.map { .string($0.rawValue) }),
                        minItems: 1
                    ),
                ],
                required: ["ids"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Analyze Photos",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.analysisRequest(from: arguments)
            try await self.requireAccess()
            return try await self.analyze(request)
        }

        Tool(
            name: "photos_pick",
            description: """
                Show the system photo picker, which can search the library for what photos show, \
                people, places, and text, so that the user can choose photos or videos. \
                Returns the metadata of the items that the user chooses, in the order chosen, \
                like photos_fetch, with no image data; \
                call photo_image_fetch or photos_contact_sheet with their @id values to see them. \
                If the user cancels, the list is empty and cancelled is true. \
                The picker closes after \(Int(pickTimeout.components.seconds)) seconds without a choice. \
                Only one picker can be open at a time. \
                Before macOS 27, the picker opens with no search text, and the user must type the search.
                """,
            inputSchema: .object(
                properties: [
                    "query": .string(
                        description: """
                            Search text that the picker opens with, such as "dog on a beach"; \
                            the user can change it. Needs macOS 27 or later; \
                            on earlier versions the picker opens with no search text, \
                            and the window title shows the query.
                            """
                    ),
                    "limit": .integer(
                        description: "How many items the user can choose",
                        default: .int(1),
                        minimum: 1
                    ),
                    "mediaType": .string(
                        description: "Show only photos or only videos; both when absent",
                        enum: MediaType.allCases.map { .string($0.rawValue) }
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Pick Photos",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let request = try Self.pickRequest(from: arguments)
            try await self.requireAccess()
            return try await self.pick(request, clientName: ToolCallContext.clientName)
        }

        Tool(
            name: "photos_save",
            description: """
                Save an image or a video file to the Photos library as a new item, unchanged. \
                Give the file as base64 data, up to \(maxSaveDataBytes) bytes after decoding, \
                or as the path of a file in a folder shared with the Files service, for a larger file. \
                Photos accepts JPEG, PNG, GIF, TIFF, HEIC, and HEIF images and MOV, MP4, and M4V videos; \
                the type is read from the content, not from the file name. \
                Returns the new item as photos_fetch does; pass its @id to photo_image_fetch to see it. \
                If Photos saves the item without giving its identifier, \
                the result has no @id, and its description says so; don't save the file again. \
                photos_fetch lists items by creation date, newest first, \
                so an item saved with an old dateCreated, or with an old date in the file, can be far down the list. \
                Each call adds a new item, even for a file that is already in the library. \
                Allowed only while "Allow tools that make changes" is on in iMCP's Photos settings.
                """,
            inputSchema: .object(
                properties: [
                    "data": .string(
                        description: """
                            The file's content in base64, or as a data URL that ends in base64 data. \
                            Give data or path, not both.
                            """
                    ),
                    "path": .string(
                        description: """
                            A file in a folder shared with the Files service: the shared folder's name, \
                            then the path inside it, such as "Downloads/sunset.heic". \
                            Needs the Files service on. Give data or path, not both.
                            """
                    ),
                    "filename": .string(
                        description: """
                            The file name that Photos keeps as the original name, such as "sunset.jpg". \
                            The extension is changed to match the content. \
                            Defaults to the file's name for path, and to none for data.
                            """
                    ),
                    "dateCreated": .string(
                        description: """
                            The date to show the item at in Photos, in ISO 8601 format. \
                            If timezone is omitted, local time is assumed. \
                            Without it, Photos uses the date in the file, or the time of saving.
                            """,
                        format: .dateTime
                    ),
                    "location": .object(
                        description: "Where the photo or video was taken, which Photos shows on its map",
                        properties: [
                            "latitude": .number(minimum: -90, maximum: 90),
                            "longitude": .number(minimum: -180, maximum: 180),
                        ],
                        required: ["latitude", "longitude"],
                        additionalProperties: false
                    ),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Save to Photos",
                readOnlyHint: false,
                destructiveHint: false,
                idempotentHint: false,
                openWorldHint: false
            )
        ) { arguments in
            // `Service.call` refuses the call first; this keeps the tool safe where it is called directly.
            guard self.areWritesEnabled() else { throw WritesDisabledError(tool: "photos_save") }
            let request = try Self.saveRequest(from: arguments)
            try await self.requireAccess()
            return try await self.save(request)
        }
    }

    // MARK: - Access

    /// Asks for access the first time, and throws when the user has not allowed it.
    private func requireAccess() async throws {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized else {
            throw PhotosError.accessDenied
        }
    }

    // MARK: - Albums

    struct Album: Equatable {
        enum Kind: String, CaseIterable {
            case album, sharedAlbum, smartAlbum, folder
        }

        var id: String
        var name: String?
        var kind: Kind
        var parentID: String?
        /// The estimated number of assets in an album,
        /// or the number of albums and folders directly in a folder.
        var numberOfItems: Int?
        /// The collection to fetch assets from, or nil for a folder.
        var collection: PHAssetCollection?

        /// The position of the album in the order of `photos_albums_list`.
        var sortKey: AlbumCursor {
            AlbumCursor(name: name ?? "", id: id)
        }

        var value: Value {
            var object: [String: Value] = [
                "@id": .string(id),
                "kind": .string(kind.rawValue),
            ]
            if let name {
                object["name"] = .string(name)
            }
            if let parentID {
                object["parent"] = .object(["@id": .string(parentID)])
            }
            if let numberOfItems {
                object["numberOfItems"] = .int(numberOfItems)
            }
            return .object(object)
        }
    }

    /// Smart albums that the tools leave out, because they show hidden photos
    /// or describe the state of iCloud uploads rather than photos.
    private static let excludedSmartAlbums: Set<PHAssetCollectionSubtype> = [
        .smartAlbumAllHidden,
        .smartAlbumUnableToUpload,
    ]

    private static func isExcluded(_ collection: PHAssetCollection) -> Bool {
        collection.assetCollectionType == .smartAlbum
            && excludedSmartAlbums.contains(collection.assetCollectionSubtype)
    }

    /// Every album, shared album, smart album, and folder,
    /// with the folder that contains each one.
    private func albums() -> [Album] {
        // Walk the folders from the top level to learn each collection's parent.
        var parents: [String: String] = [:]
        var folders: [PHCollectionList] = []
        var pending: [PHCollectionList?] = [nil]
        while let folder = pending.popLast() {
            let children =
                folder.map { PHCollection.fetchCollections(in: $0, options: nil) }
                ?? PHCollectionList.fetchTopLevelUserCollections(with: nil)
            for index in 0 ..< children.count {
                let child = children.object(at: index)
                if let folder {
                    parents[child.localIdentifier] = folder.localIdentifier
                }
                if let list = child as? PHCollectionList {
                    folders.append(list)
                    pending.append(list)
                }
            }
        }

        var albums: [Album] = []
        var seen: Set<String> = []
        func append(_ album: Album) {
            guard seen.insert(album.id).inserted else { return }
            albums.append(album)
        }

        for type in [PHAssetCollectionType.album, .smartAlbum] {
            let collections = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for index in 0 ..< collections.count {
                let collection = collections.object(at: index)
                guard !Self.isExcluded(collection) else { continue }
                let kind: Album.Kind =
                    switch collection.assetCollectionType {
                    case .smartAlbum: .smartAlbum
                    default: collection.assetCollectionSubtype == .albumCloudShared ? .sharedAlbum : .album
                    }
                let count = collection.estimatedAssetCount
                append(
                    Album(
                        id: collection.localIdentifier,
                        name: collection.localizedTitle,
                        kind: kind,
                        parentID: parents[collection.localIdentifier],
                        numberOfItems: count == NSNotFound ? nil : count,
                        collection: collection
                    )
                )
            }
        }

        for folder in folders {
            append(
                Album(
                    id: folder.localIdentifier,
                    name: folder.localizedTitle,
                    kind: .folder,
                    parentID: parents[folder.localIdentifier]
                )
            )
        }
        return Self.countingFolderChildren(albums)
    }

    /// Sets each folder's number of items to the number of albums and folders directly in it.
    static func countingFolderChildren(_ albums: [Album]) -> [Album] {
        var counts: [String: Int] = [:]
        for album in albums {
            if let parentID = album.parentID {
                counts[parentID, default: 0] += 1
            }
        }
        return albums.map { album in
            guard album.kind == .folder else { return album }
            var folder = album
            folder.numberOfItems = counts[album.id, default: 0]
            return folder
        }
    }

    /// The album with an identifier, or with a name without regard to case or diacritics.
    private func assetCollection(for album: String) throws -> PHAssetCollection {
        let byID = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil)
        if let collection = byID.firstObject, !Self.isExcluded(collection) {
            return collection
        }

        let named = albums().filter {
            $0.id == album || $0.name.map { Self.namesMatch($0, album) } == true
        }
        let collections = named.filter { $0.collection != nil }
        if collections.count == 1, let collection = collections[0].collection {
            return collection
        }
        if collections.count > 1 {
            throw PhotosError.ambiguousAlbum(album, collections.map(\.id))
        }
        if !named.isEmpty {
            throw PhotosError.albumIsFolder(album)
        }
        throw PhotosError.albumNotFound(album)
    }

    static func namesMatch(_ name: String, _ other: String) -> Bool {
        name.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// A position in the order of `photos_albums_list`:
    /// the name and identifier of the last item that a call returned.
    ///
    /// Items are in `localizedStandardCompare` order of name, and items with equal names
    /// are in order of identifier, so the position stays exact when albums are added between calls.
    struct AlbumCursor: Comparable, LosslessStringConvertible {
        /// The item's name, or an empty string when it has none.
        var name: String
        var id: String

        init(name: String, id: String) {
            self.name = name
            self.id = id
        }

        /// Decodes a cursor from its description.
        init?(_ description: String) {
            var base64 = description.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            guard
                let data = Data(base64Encoded: base64),
                let text = String(data: data, encoding: .utf8),
                let separator = text.firstIndex(of: "\n")
            else {
                return nil
            }
            // The identifier comes first because a name can contain a newline.
            let id = String(text[..<separator])
            guard !id.isEmpty else { return nil }
            self.init(name: String(text[text.index(after: separator)...]), id: id)
        }

        /// The cursor as URL-safe Base64 text.
        var description: String {
            Data("\(id)\n\(name)".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        static func < (lhs: AlbumCursor, rhs: AlbumCursor) -> Bool {
            String.localizedStandardPrecedes((lhs.name, lhs.id), (rhs.name, rhs.id))
        }
    }

    struct AlbumListRequest: Equatable {
        var folder: String?
        var query: String?
        /// The kinds to list, or nil for every kind.
        var kinds: Set<Album.Kind>?
        var limit = defaultAlbumLimit
        var cursor: AlbumCursor?
    }

    static func albumListRequest(from arguments: [String: Value]) throws -> AlbumListRequest {
        var request = AlbumListRequest()
        request.folder = try argument("folder", in: arguments, as: \.stringValue)
        if let query = try argument("query", in: arguments, as: \.stringValue) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PhotosError.invalidArgument("query must not be empty")
            }
            request.query = trimmed
        }
        if let kinds = try argument("kind", in: arguments, as: \.arrayValue) {
            guard !kinds.isEmpty else {
                throw PhotosError.invalidArgument("kind must not be empty")
            }
            request.kinds = Set(
                try kinds.map { value in
                    guard let name = value.stringValue, let kind = Album.Kind(rawValue: name) else {
                        let names = Album.Kind.allCases.map(\.rawValue).joined(separator: ", ")
                        throw PhotosError.invalidArgument("kind must contain only \(names)")
                    }
                    return kind
                }
            )
        }
        if let limit = try argument("limit", in: arguments, as: exactInt) {
            guard limit >= 1 else {
                throw PhotosError.invalidArgument("limit must be a positive integer")
            }
            request.limit = limit
        }
        if let cursor = try argument("cursor", in: arguments, as: \.stringValue) {
            guard let parsed = AlbumCursor(cursor) else {
                throw PhotosError.invalidArgument("cursor must be a nextCursor value from photos_albums_list")
            }
            request.cursor = parsed
        }
        return request
    }

    /// The folder with an identifier, or with a name without regard to case or diacritics.
    static func folder(_ folder: String, in albums: [Album]) throws -> Album {
        if let match = albums.first(where: { $0.id == folder }) {
            guard match.kind == .folder else {
                throw PhotosError.folderIsAlbum(folder)
            }
            return match
        }
        let named = albums.filter { $0.name.map { namesMatch($0, folder) } == true }
        let folders = named.filter { $0.kind == .folder }
        if folders.count == 1 {
            return folders[0]
        }
        if folders.count > 1 {
            throw PhotosError.ambiguousFolder(folder, folders.map(\.id))
        }
        if !named.isEmpty {
            throw PhotosError.folderIsAlbum(folder)
        }
        throw PhotosError.folderNotFound(folder)
    }

    /// Returns one page of the albums and folders that a `photos_albums_list` request lists.
    ///
    /// - Returns: The items in order, the position of the last one when more items remain,
    ///   and the folder that the request names.
    static func albumPage(
        of albums: [Album],
        for request: AlbumListRequest
    ) throws -> (items: [Album], nextCursor: AlbumCursor?, folder: Album?) {
        let folder = try request.folder.map { try Self.folder($0, in: albums) }
        let matching: [Album] = albums.filter { album in
            if let folder {
                guard album.parentID == folder.id else { return false }
            } else if request.query == nil {
                guard album.parentID == nil else { return false }
            }
            if let kinds = request.kinds, !kinds.contains(album.kind) {
                return false
            }
            if let query = request.query {
                guard let name = album.name else { return false }
                return name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            return true
        }
        let remaining: [Album] =
            matching
            .filter { album in request.cursor.map { $0 < album.sortKey } ?? true }
            .sorted { $0.sortKey < $1.sortKey }
        let items = Array(remaining.prefix(request.limit))
        let nextCursor = remaining.count > items.count ? items.last?.sortKey : nil
        return (items, nextCursor, folder)
    }

    // MARK: - Fetch

    enum MediaType: String, CaseIterable {
        case photo, video

        var assetMediaType: PHAssetMediaType {
            switch self {
            case .photo: .image
            case .video: .video
            }
        }
    }

    /// The `PHAssetMediaSubtype` values that `photos_fetch` filters on and reports.
    enum Subtype: String, CaseIterable {
        case screenshot, livePhoto, panorama, hdr, depthEffect, animation, spatial
        case slomo, timelapse, screenRecording, cinematic

        var mediaSubtype: PHAssetMediaSubtype {
            switch self {
            case .screenshot: .photoScreenshot
            case .livePhoto: .photoLive
            case .panorama: .photoPanorama
            case .hdr: .photoHDR
            case .depthEffect: .photoDepthEffect
            // The Xcode 26 SDK does not declare `.photoAnimation`, although macOS 10.15 has it,
            // so this uses its value, which the Xcode 27 SDK declares as `1 << 6`.
            case .animation: PHAssetMediaSubtype(rawValue: 1 << 6)
            case .spatial: .spatialMedia
            case .slomo: .videoHighFrameRate
            case .timelapse: .videoTimelapse
            case .screenRecording: .videoScreenRecording
            case .cinematic: .videoCinematic
            }
        }

        /// The subtypes that a set of media subtypes contains, in declaration order.
        static func subtypes(in mediaSubtypes: PHAssetMediaSubtype) -> [Subtype] {
            allCases.filter { mediaSubtypes.contains($0.mediaSubtype) }
        }
    }

    /// A circle on the Earth's surface.
    struct Region: Equatable {
        var latitude: Double
        var longitude: Double
        /// The radius in meters.
        var radius: Double

        func contains(_ location: CLLocation?) -> Bool {
            guard let location, CLLocationCoordinate2DIsValid(location.coordinate) else {
                return false
            }
            let center = CLLocation(latitude: latitude, longitude: longitude)
            return location.distance(from: center) <= radius
        }
    }

    /// A position in the newest-first order of `photos_fetch`:
    /// the creation date and local identifier of the last item that a call examined.
    ///
    /// Items with the same creation date are in descending order of local identifier,
    /// so the position stays exact when photos are added between calls
    /// or several photos have the same creation date.
    struct Cursor: Equatable, LosslessStringConvertible {
        var creationDate: Date
        var localIdentifier: String

        init(creationDate: Date, localIdentifier: String) {
            self.creationDate = creationDate
            self.localIdentifier = localIdentifier
        }

        /// Decodes a cursor from its description.
        init?(_ description: String) {
            var base64 = description.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            guard
                let data = Data(base64Encoded: base64),
                let text = String(data: data, encoding: .utf8),
                let separator = text.firstIndex(of: "\n"),
                let interval = Double(text[..<separator]),
                interval.isFinite
            else {
                return nil
            }
            let identifier = String(text[text.index(after: separator)...])
            guard !identifier.isEmpty else { return nil }
            self.init(
                creationDate: Date(timeIntervalSinceReferenceDate: interval),
                localIdentifier: identifier
            )
        }

        /// The cursor as URL-safe Base64 text.
        /// The time interval's description converts back to the same `Double`,
        /// so the decoded date is equal to the date in the library.
        var description: String {
            let text = "\(creationDate.timeIntervalSinceReferenceDate)\n\(localIdentifier)"
            return Data(text.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        /// Whether a position comes after this one in newest-first order.
        func precedes(_ other: Cursor) -> Bool {
            other.creationDate < creationDate
                || (other.creationDate == creationDate && other.localIdentifier < localIdentifier)
        }
    }

    struct FetchRequest: Equatable {
        var album: String?
        var startDate: Date?
        var endDate: Date?
        var mediaType: MediaType?
        var subtypes: [Subtype] = []
        var favoritesOnly = false
        var query: String?
        var near: Region?
        var limit = defaultLimit
        var cursor: Cursor?

        /// Whether the service filters fetched assets itself,
        /// because PhotoKit cannot apply `query` or `near`.
        var filtersFetchedAssets: Bool {
            query != nil || near != nil
        }

        /// The conditions that PhotoKit applies, which use only the asset keys that it accepts.
        /// The album is not among them: PhotoKit fetches from an album with `fetchAssets(in:options:)`.
        var predicate: NSPredicate {
            var predicates: [NSPredicate] = []
            if let mediaType {
                predicates.append(
                    NSPredicate(format: "mediaType == %ld", mediaType.assetMediaType.rawValue)
                )
            } else {
                predicates.append(
                    NSPredicate(
                        format: "mediaType == %ld OR mediaType == %ld",
                        PHAssetMediaType.image.rawValue,
                        PHAssetMediaType.video.rawValue
                    )
                )
            }
            if !subtypes.isEmpty {
                let mask = subtypes.reduce(PHAssetMediaSubtype()) { $0.union($1.mediaSubtype) }
                predicates.append(NSPredicate(format: "(mediaSubtypes & %lu) != 0", mask.rawValue))
            }
            if favoritesOnly {
                predicates.append(NSPredicate(format: "isFavorite == YES"))
            }
            if let startDate {
                predicates.append(NSPredicate(format: "creationDate >= %@", startDate as NSDate))
            }
            if let endDate {
                predicates.append(NSPredicate(format: "creationDate < %@", endDate as NSDate))
            }
            if let cursor {
                // Items with the cursor's date are filtered by identifier after the fetch.
                predicates.append(NSPredicate(format: "creationDate <= %@", cursor.creationDate as NSDate))
            }
            return NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
    }

    static func fetchRequest(from arguments: [String: Value]) throws -> FetchRequest {
        var request = FetchRequest()
        request.album = try argument("album", in: arguments, as: \.stringValue)
        if let start = try argument("start", in: arguments, as: \.stringValue) {
            guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: start) else {
                throw PhotosError.invalidArgument("start must be an ISO 8601 date")
            }
            request.startDate = Calendar.current.normalizedStartDate(from: parsed.date, isDateOnly: parsed.isDateOnly)
        }
        if let end = try argument("end", in: arguments, as: \.stringValue) {
            guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: end) else {
                throw PhotosError.invalidArgument("end must be an ISO 8601 date")
            }
            request.endDate = Calendar.current.normalizedEndDate(from: parsed.date, isDateOnly: parsed.isDateOnly)
        }
        if let mediaType = try argument("mediaType", in: arguments, as: \.stringValue) {
            guard let parsed = MediaType(rawValue: mediaType) else {
                throw PhotosError.invalidArgument("mediaType must be photo or video")
            }
            request.mediaType = parsed
        }
        if let subtypes = try argument("subtypes", in: arguments, as: \.arrayValue) {
            guard !subtypes.isEmpty else {
                throw PhotosError.invalidArgument("subtypes must not be empty")
            }
            request.subtypes = try subtypes.map { value in
                guard let name = value.stringValue, let subtype = Subtype(rawValue: name) else {
                    let names = Subtype.allCases.map(\.rawValue).joined(separator: ", ")
                    throw PhotosError.invalidArgument("subtypes must contain only \(names)")
                }
                return subtype
            }
        }
        request.favoritesOnly = try argument("favorite", in: arguments, as: \.boolValue) ?? false
        if let query = try argument("query", in: arguments, as: \.stringValue) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PhotosError.invalidArgument("query must not be empty")
            }
            request.query = trimmed
        }
        if let near = try argument("near", in: arguments, as: \.objectValue) {
            request.near = try region(from: near)
        }
        if let limit = try argument("limit", in: arguments, as: exactInt) {
            guard limit >= 1 else {
                throw PhotosError.invalidArgument("limit must be a positive integer")
            }
            request.limit = limit
        }
        if let cursor = try argument("cursor", in: arguments, as: \.stringValue) {
            guard let parsed = Cursor(cursor) else {
                throw PhotosError.invalidArgument("cursor must be a nextCursor value from photos_fetch")
            }
            request.cursor = parsed
        }
        return request
    }

    private static func region(from object: [String: Value]) throws -> Region {
        let unknown = Set(object.keys).subtracting(["latitude", "longitude", "radius"])
        guard unknown.isEmpty else {
            throw PhotosError.invalidArgument(
                "near has unknown properties: \(unknown.sorted().joined(separator: ", "))"
            )
        }
        let latitude = try coordinate("latitude", of: "near", in: object, within: -90 ... 90)
        let longitude = try coordinate("longitude", of: "near", in: object, within: -180 ... 180)
        guard let radius = object["radius"].flatMap(number), radius > 0, radius.isFinite else {
            throw PhotosError.invalidArgument("near.radius must be a positive number of meters")
        }
        return Region(latitude: latitude, longitude: longitude, radius: radius)
    }

    /// The latitude or longitude `name` of the object argument `parent`, checked to be within `range`.
    private static func coordinate(
        _ name: String,
        of parent: String,
        in object: [String: Value],
        within range: ClosedRange<Double>
    ) throws -> Double {
        guard let value = object[name].flatMap(number), range.contains(value) else {
            throw PhotosError.invalidArgument(
                "\(parent).\(name) must be a number from \(Int(range.lowerBound)) to \(Int(range.upperBound))"
            )
        }
        return value
    }

    /// Whether an asset's caption, keywords, or file name contains the query,
    /// without regard to case or diacritics.
    static func matches(query: String, caption: String?, keywords: [String], filename: String?) -> Bool {
        let fields = [caption, filename].compactMap { $0 } + keywords
        return fields.contains {
            $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Returns one page of a newest-first sequence of items.
    ///
    /// The items must be in descending order of creation date.
    /// PhotoKit cannot sort by a second key, so the page reads each run of items
    /// with the same creation date together and orders the run by descending local identifier,
    /// so that every call sees those items in the same order.
    /// For this reason a page can read more items than `limit` or `scanLimit`:
    /// at most the rest of one such run, and the one item after it that ends the run.
    /// The page stops before it reads another run when it is full or has examined `scanLimit` items.
    /// Items without a creation date are skipped, because a cursor cannot hold their position.
    ///
    /// - Parameters:
    ///   - count: The number of items.
    ///   - item: Returns the item at an index; it is called at most once for each index,
    ///     and only for the items that the page needs.
    ///   - key: Returns an item's position, or nil when it has no creation date.
    ///   - cursor: The position after which the page starts.
    ///   - limit: The most items to return.
    ///   - scanLimit: The most items to examine, when `matches` filters them.
    ///   - matches: Whether to return an item.
    /// - Returns: The matching items, and the position of the last examined item
    ///   when more items remain.
    static func page<Item>(
        count: Int,
        item: (Int) -> Item,
        key: (Item) -> Cursor?,
        after cursor: Cursor?,
        limit: Int,
        scanLimit: Int? = nil,
        matches: (Item) -> Bool = { _ in true }
    ) -> (items: [Item], nextCursor: Cursor?) {
        var results: [Item] = []
        var scanned = 0
        var last: Cursor?
        var index = 0
        // The item that ended the previous run, which starts the next one.
        var lookahead: (item: Item, key: Cursor)?

        func nextItem() -> (item: Item, key: Cursor)? {
            while index < count {
                let candidate = item(index)
                index += 1
                if let candidateKey = key(candidate) {
                    return (candidate, candidateKey)
                }
            }
            return nil
        }

        func isFull() -> Bool {
            results.count == limit || scanLimit.map { scanned >= $0 } == true
        }

        while true {
            if isFull() {
                let hasMore = lookahead != nil || index < count
                return (results, hasMore ? last : nil)
            }
            guard let first = lookahead ?? nextItem() else { break }
            lookahead = nil
            var group = [first]
            while let next = nextItem() {
                guard next.key.creationDate == first.key.creationDate else {
                    lookahead = next
                    break
                }
                group.append(next)
            }
            group.sort { $0.key.localIdentifier > $1.key.localIdentifier }

            for (candidate, candidateKey) in group {
                if let cursor, !cursor.precedes(candidateKey) {
                    continue
                }
                if isFull() {
                    return (results, last)
                }
                scanned += 1
                last = candidateKey
                if matches(candidate) {
                    results.append(candidate)
                }
            }
        }
        return (results, nil)
    }

    private func fetch(_ request: FetchRequest) throws -> Value {
        let collection = try request.album.map(assetCollection(for:))

        let options = PHFetchOptions()
        options.predicate = request.predicate
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        Self.prefetchExtendedMetadata(options)
        let assets =
            collection.map { PHAsset.fetchAssets(in: $0, options: options) }
            ?? PHAsset.fetchAssets(with: options)

        let page = Self.page(
            count: assets.count,
            item: assets.object(at:),
            key: { asset in
                asset.creationDate.map { Cursor(creationDate: $0, localIdentifier: asset.localIdentifier) }
            },
            after: request.cursor,
            limit: request.limit,
            scanLimit: request.filtersFetchedAssets ? maxScannedAssets : nil,
            matches: { asset in
                if let near = request.near, !near.contains(asset.location) {
                    return false
                }
                if let query = request.query {
                    guard let metadata = Self.searchableMetadata(of: asset) else { return false }
                    return Self.matches(
                        query: query,
                        caption: metadata.caption,
                        keywords: metadata.keywords,
                        filename: metadata.filename
                    )
                }
                return true
            }
        )

        let items = page.items.map { asset in
            Self.value(of: asset, metadata: Self.metadata(of: asset, resource: Self.primaryResource(of: asset)))
        }
        var list: [String: Value] = [
            "@context": "https://schema.org",
            "@type": "ItemList",
            "name": .string(collection?.localizedTitle ?? "Photos"),
            "numberOfItems": .int(items.count),
            "itemListElement": .array(items),
        ]
        if let nextCursor = page.nextCursor {
            list["nextCursor"] = .string(nextCursor.description)
        }
        return .object(list)
    }

    /// An asset as an `ImageObject` or a `VideoObject`, without the properties it has no value for.
    private static func value(of asset: PHAsset, metadata: AssetMetadata) -> Value {
        var object: [String: Value] = [
            "@type": asset.mediaType == .video ? "VideoObject" : "ImageObject",
            "@id": .string(asset.localIdentifier),
            "width": .int(asset.pixelWidth),
            "height": .int(asset.pixelHeight),
            "favorite": .bool(asset.isFavorite),
            "edited": .bool(asset.hasAdjustments),
        ]
        if let filename = metadata.filename {
            object["name"] = .string(filename)
        }
        if let caption = metadata.caption, !caption.isEmpty {
            object["caption"] = .string(caption)
        }
        if !metadata.keywords.isEmpty {
            object["keywords"] = .array(metadata.keywords.map { .string($0) })
        }
        if let date = asset.creationDate {
            object["dateCreated"] = .string(date.formatted(.iso8601))
        }
        if let date = asset.modificationDate {
            object["dateModified"] = .string(date.formatted(.iso8601))
        }
        if asset.mediaType == .video, let duration = iso8601Duration(asset.duration) {
            object["duration"] = .string(duration)
        }
        if let encodingFormat = metadata.encodingFormat {
            object["encodingFormat"] = .string(encodingFormat)
        }
        if let contentSize = metadata.contentSize {
            object["contentSize"] = .int(contentSize)
        }
        if let location = asset.location, let coordinates = geoCoordinates(location) {
            object["contentLocation"] = coordinates
        }
        if let rating = metadata.rating {
            object["rating"] = .int(rating)
        }
        let subtypes = Subtype.subtypes(in: asset.mediaSubtypes)
        if !subtypes.isEmpty {
            object["subtypes"] = .array(subtypes.map { .string($0.rawValue) })
        }
        return .object(object)
    }

    /// A duration in seconds in ISO 8601 format, such as `PT1M5.5S`, to a tenth of a second.
    static func iso8601Duration(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let tenths = Int((seconds * 10).rounded())
        let hours = tenths / 36_000
        let minutes = tenths % 36_000 / 600
        let remainder = tenths % 600
        var text = "PT"
        if hours > 0 { text += "\(hours)H" }
        if minutes > 0 { text += "\(minutes)M" }
        if remainder > 0 || (hours == 0 && minutes == 0) {
            text += remainder % 10 == 0 ? "\(remainder / 10)S" : "\(remainder / 10).\(remainder % 10)S"
        }
        return text
    }

    /// A location as Schema.org `GeoCoordinates`, with the elevation when it is known.
    static func geoCoordinates(_ location: CLLocation) -> Value? {
        guard CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
        var object: [String: Value] = [
            "@type": "GeoCoordinates",
            "latitude": .double(location.coordinate.latitude),
            "longitude": .double(location.coordinate.longitude),
        ]
        if location.verticalAccuracy >= 0 {
            object["elevation"] = .double(location.altitude)
        }
        return .object(object)
    }

    /// The resource that holds an asset's original photo or video.
    private static func primaryResource(of asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let type: PHAssetResourceType = asset.mediaType == .video ? .video : .photo
        return resources.first { $0.type == type } ?? resources.first
    }

    // MARK: - Metadata That Needs macOS 26 or 27

    /// The properties of an asset that are only on some versions of macOS.
    struct AssetMetadata: Equatable {
        var filename: String?
        var caption: String?
        var keywords: [String] = []
        var encodingFormat: String?
        var contentSize: Int?
        var rating: Int?
    }

    // The macOS 27 symbols are not in the Xcode 26 SDK, so each use needs
    // `#if compiler(>=6.4)` as well as `#available`.
    // Every Xcode 26 release has Swift 6.3 or earlier, and every Xcode 27 release has Swift 6.4 or later.

    /// Whether `photos_fetch` can match `query`, which needs the extended metadata of macOS 27.
    static var canMatchQuery: Bool {
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                return true
            }
        #endif
        return false
    }

    /// Fetches the extended metadata with the assets, on macOS 27 or later.
    private static func prefetchExtendedMetadata(_ options: PHFetchOptions) {
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                options.prefetchAssetExtendedMetadata = true
            }
        #endif
    }

    /// The caption, keywords, and file name that `query` matches, or nil before macOS 27.
    private static func searchableMetadata(of asset: PHAsset) -> AssetMetadata? {
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                let extended = asset.extendedMetadata
                return AssetMetadata(
                    filename: extended.originalFilename,
                    caption: extended.caption,
                    keywords: extended.keywords
                )
            }
        #endif
        return nil
    }

    private static func metadata(of asset: PHAsset, resource: PHAssetResource?) -> AssetMetadata {
        var metadata = AssetMetadata()
        if #available(macOS 26, *) {
            metadata.encodingFormat = asset.contentType.preferredMIMEType ?? asset.contentType.identifier
        }
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                let extended = asset.extendedMetadata
                metadata.filename = extended.originalFilename
                metadata.caption = extended.caption
                metadata.keywords = extended.keywords
                metadata.contentSize = resource?.dataSize
                if asset.rating != .unset {
                    metadata.rating = asset.rating.rawValue
                }
                return metadata
            }
        #endif
        metadata.filename = resource?.originalFilename
        return metadata
    }

    // MARK: - Images

    enum ImageOutput: String, CaseIterable {
        case image, reference
    }

    struct ImageRequest: Equatable {
        var id: String
        var maxDimension = defaultMaxDimension
        var original = false
        var output = ImageOutput.image
        var fullSize = false
    }

    static func imageRequest(from arguments: [String: Value]) throws -> ImageRequest {
        guard let id = try argument("id", in: arguments, as: \.stringValue), !id.isEmpty else {
            throw PhotosError.invalidArgument("id must be the @id of a photo from photos_fetch")
        }
        var request = ImageRequest(id: id)
        if let maxDimension = try argument("maxDimension", in: arguments, as: exactInt) {
            guard (1 ... maxMaxDimension).contains(maxDimension) else {
                throw PhotosError.invalidArgument("maxDimension must be from 1 to \(maxMaxDimension)")
            }
            request.maxDimension = maxDimension
        }
        request.original = try argument("original", in: arguments, as: \.boolValue) ?? false
        request.output = try output(from: arguments)
        request.fullSize = try argument("fullSize", in: arguments, as: \.boolValue) ?? false
        if request.fullSize, request.output != .reference {
            throw PhotosError.invalidArgument("fullSize needs output set to reference")
        }
        return request
    }

    struct ContactSheetRequest: Equatable {
        var ids: [String]
        var output = ImageOutput.image
    }

    static func contactSheetRequest(from arguments: [String: Value]) throws -> ContactSheetRequest {
        ContactSheetRequest(
            ids: try photoIDs(from: arguments, maxCount: maxContactSheetCount),
            output: try output(from: arguments)
        )
    }

    /// The `ids` argument of a tool that takes several photos.
    private static func photoIDs(from arguments: [String: Value], maxCount: Int) throws -> [String] {
        guard let values = try argument("ids", in: arguments, as: \.arrayValue) else {
            throw PhotosError.invalidArgument("ids must be an array of @id values from photos_fetch")
        }
        guard (1 ... maxCount).contains(values.count) else {
            throw PhotosError.invalidArgument("ids must have 1 to \(maxCount) values")
        }
        return try values.enumerated().map { index, value in
            guard let id = value.stringValue, !id.isEmpty else {
                throw PhotosError.invalidArgument("ids[\(index)] must be the @id of a photo from photos_fetch")
            }
            return id
        }
    }

    private static func output(from arguments: [String: Value]) throws -> ImageOutput {
        guard let output = try argument("output", in: arguments, as: \.stringValue) else {
            return .image
        }
        guard let parsed = ImageOutput(rawValue: output) else {
            throw PhotosError.invalidArgument("output must be image or reference")
        }
        return parsed
    }

    /// The photo or video with an identifier.
    /// A hidden asset gets the same error as an unknown identifier,
    /// because fetching by identifier includes hidden assets.
    private func visibleAsset(withID id: String) throws -> PHAsset {
        guard let result = visibleAssets(withIDs: [id])[id] else {
            throw PhotosError.photoNotFound(id)
        }
        return try result.get()
    }

    private func visibleAssets(withIDs ids: [String]) -> [String: Result<PHAsset, PhotosError>] {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: Array(Set(ids)), options: nil)
        var assets: [String: PHAsset] = [:]
        for index in 0 ..< fetched.count {
            let asset = fetched.object(at: index)
            guard !asset.isHidden, asset.mediaType == .image || asset.mediaType == .video else { continue }
            assets[asset.localIdentifier] = asset
        }
        var results: [String: Result<PHAsset, PhotosError>] = [:]
        for id in ids {
            results[id] = assets[id].map { .success($0) } ?? .failure(.photoNotFound(id))
        }
        return results
    }

    private func image(for request: ImageRequest) async throws -> Value {
        let asset = try visibleAsset(withID: request.id)
        if request.fullSize {
            return try await fullSizeFile(of: asset, original: request.original)
        }

        let size = Self.targetSize(
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            maxDimension: request.maxDimension
        )
        let image = try await Self.requestImage(
            for: asset,
            targetSize: size,
            contentMode: .aspectFit,
            original: request.original
        )
        let data = try Self.jpegData(Self.sRGBImage(image), quality: jpegQuality)
        switch request.output {
        case .image:
            return .data(mimeType: "image/jpeg", data)
        case .reference:
            let url = try Self.writeReferenceFile(data, pathExtension: "jpg")
            return Self.referenceValue(
                id: request.id,
                url: url,
                encodingFormat: "image/jpeg",
                size: data.count,
                width: image.width,
                height: image.height
            )
        }
    }

    /// The size that fits an image's longest edge to a length, without enlarging it.
    static func targetSize(width: Int, height: Int, maxDimension: Int) -> CGSize {
        guard width > 0, height > 0 else {
            return CGSize(width: maxDimension, height: maxDimension)
        }
        let scale = min(1, Double(maxDimension) / Double(max(width, height)))
        return CGSize(
            width: max(1, (Double(width) * scale).rounded()),
            height: max(1, (Double(height) * scale).rounded())
        )
    }

    /// Writes the full-size image file of a photo, with its metadata, and returns a reference to it.
    private func fullSizeFile(of asset: PHAsset, original: Bool) async throws -> Value {
        guard asset.mediaType == .image else {
            throw PhotosError.invalidArgument("fullSize is only for photos, and \(asset.localIdentifier) is a video")
        }

        let url: URL
        let type: UTType?
        if original {
            let resources = PHAssetResource.assetResources(for: asset)
            guard let resource = resources.first(where: { $0.type == .photo }) else {
                throw PhotosError.noImageFile(asset.localIdentifier)
            }
            type = UTType(resource.uniformTypeIdentifier)
            url = try await Self.writeResource(
                resource,
                of: asset,
                pathExtension: type?.preferredFilenameExtension ?? "dat"
            )
        } else {
            let (data, uti) = try await Self.requestImageData(for: asset)
            type = uti.flatMap(UTType.init)
            url = try Self.writeReferenceFile(data, pathExtension: type?.preferredFilenameExtension ?? "dat")
        }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        var width: Int?
        var height: Int?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        {
            width = properties[kCGImagePropertyPixelWidth] as? Int
            height = properties[kCGImagePropertyPixelHeight] as? Int
        }
        return Self.referenceValue(
            id: asset.localIdentifier,
            url: url,
            encodingFormat: type?.preferredMIMEType ?? type?.identifier,
            size: size,
            width: width,
            height: height
        )
    }

    private func contactSheet(for request: ContactSheetRequest) async throws -> Value {
        let found = visibleAssets(withIDs: request.ids)
        var assets: [PHAsset] = []
        for (index, id) in request.ids.enumerated() {
            guard let asset = try? found[id]?.get() else {
                throw PhotosError.contactSheetPhotoNotFound(id, position: index + 1)
            }
            assets.append(asset)
        }

        let thumbnailSize = CGSize(width: ContactSheet.thumbnailSize, height: ContactSheet.thumbnailSize)
        // Cancellation ends the call; any other failure leaves a "Not available" cell.
        let thumbnails = try await withThrowingTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, asset) in assets.enumerated() {
                group.addTask {
                    do {
                        let image = try await Self.requestImage(
                            for: asset,
                            targetSize: thumbnailSize,
                            contentMode: .aspectFit,
                            original: false
                        )
                        return (index, image)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        log.error("Contact sheet thumbnail \(index + 1) failed: \(error.localizedDescription)")
                        return (index, nil)
                    }
                }
            }
            var thumbnails = [CGImage?](repeating: nil, count: assets.count)
            for try await (index, image) in group {
                thumbnails[index] = image
            }
            return thumbnails
        }

        try Task.checkCancellation()
        let sheet = try ContactSheet.render(thumbnails)
        let data = try ContactSheet.jpegData(sheet)
        switch request.output {
        case .image:
            return .data(mimeType: "image/jpeg", data)
        case .reference:
            try Task.checkCancellation()
            let url = try Self.writeReferenceFile(data, pathExtension: "jpg")
            return Self.referenceValue(
                id: nil,
                url: url,
                encodingFormat: "image/jpeg",
                size: data.count,
                width: sheet.width,
                height: sheet.height
            )
        }
    }

    // MARK: - Analysis

    enum AnalysisFeature: String, CaseIterable {
        case labels, text, animals
    }

    struct AnalysisRequest: Equatable {
        var ids: [String]
        var features = Set(AnalysisFeature.allCases)
    }

    static func analysisRequest(from arguments: [String: Value]) throws -> AnalysisRequest {
        var request = AnalysisRequest(ids: try photoIDs(from: arguments, maxCount: maxAnalyzeCount))
        if let values = try argument("features", in: arguments, as: \.arrayValue) {
            let features = values.compactMap { $0.stringValue.flatMap(AnalysisFeature.init) }
            guard !features.isEmpty, features.count == values.count else {
                let names = AnalysisFeature.allCases.map(\.rawValue).joined(separator: ", ")
                throw PhotosError.invalidArgument("features must have one or more of \(names)")
            }
            request.features = Set(features)
        }
        return request
    }

    /// What Vision found in one photo, with nil for a feature that the request didn't ask for.
    struct Analysis: Equatable {
        struct Label: Equatable {
            var name: String
            var confidence: Float

            var value: Value {
                .object([
                    "name": .string(name),
                    "confidence": .double((Double(confidence) * 100).rounded() / 100),
                ])
            }
        }

        var labels: [Label]?
        /// The lines of text, in the order that Vision reads them.
        var text: [String]?
        var animals: [Label]?

        /// The properties that the analysis adds to a photo in the result.
        var properties: [String: Value] {
            var properties: [String: Value] = [:]
            if let labels {
                properties["labels"] = .array(labels.map(\.value))
            }
            if let text {
                let text = text.joined(separator: "\n")
                let cut = text.prefix(maxAnalyzedTextLength)
                properties["text"] = .string(String(cut))
                if cut.endIndex < text.endIndex {
                    properties["textTruncated"] = true
                }
            }
            if let animals {
                properties["animals"] = .array(animals.map(\.value))
            }
            return properties
        }
    }

    /// The labels to report: at least 0.1 confident, most confident first, at most 10.
    static func topLabels(_ labels: [Analysis.Label]) -> [Analysis.Label] {
        Array(
            labels
                .filter { $0.confidence >= 0.1 }
                .sorted { ($0.confidence, $1.name) > ($1.confidence, $0.name) }
                .prefix(10)
        )
    }

    /// Finds the features in an image with Vision.
    ///
    /// Vision reports a cancelled task with an error of its own, which this turns into `CancellationError`.
    static func analyze(_ image: CGImage, features: Set<AnalysisFeature>) async throws -> Analysis {
        let handler = ImageRequestHandler(image)
        var analysis = Analysis()
        do {
            if features.contains(.labels) {
                // Vision gives every label that it knows a confidence, and most are near 0.
                let observations = try await handler.perform(ClassifyImageRequest())
                analysis.labels = topLabels(
                    observations
                        .filter { $0.hasMinimumPrecision(0.1, forRecall: 0.8) }
                        .map { Analysis.Label(name: $0.identifier, confidence: $0.confidence) }
                )
            }
            if features.contains(.text) {
                var request = RecognizeTextRequest()
                // Without this, Vision finds no text in Japanese, Korean, or Arabic, among others.
                request.automaticallyDetectsLanguage = true
                let observations = try await handler.perform(request)
                analysis.text = observations.compactMap { $0.topCandidates(1).first?.string }
            }
            if features.contains(.animals) {
                let observations = try await handler.perform(RecognizeAnimalsRequest())
                analysis.animals = observations.compactMap { observation in
                    observation.labels.first.map {
                        Analysis.Label(name: $0.identifier.lowercased(), confidence: $0.confidence)
                    }
                }
            }
        } catch VisionError.requestCancelled {
            throw CancellationError()
        }
        return analysis
    }

    /// Loads Vision's models in the background if the service is on and has full access to Photos,
    /// at most once for each launch.
    ///
    /// The first time that iMCP uses the models, macOS prepares them, which can take most of a minute.
    /// Doing it here starts that work before the first `photos_analyze` call,
    /// which still waits for what is left of it.
    /// Some scripts, such as Arabic, have a model of their own, which this doesn't load.
    /// This never asks for access.
    func warmVisionModelsIfNeeded() {
        Self.visionWarmUp.startIfNeeded(
            isServiceOn: UserDefaults.standard.bool(forKey: Self.enabledKey),
            hasFullAccess: PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
        ) {
            await Self.warmVisionModels()
        }
    }

    private static let visionWarmUp = WarmUp()

    /// Runs each Vision request once, on a small image of a word.
    private static func warmVisionModels() async {
        guard let image = warmUpImage() else { return }
        do {
            _ = try await analyze(image, features: Set(AnalysisFeature.allCases))
            log.info("Warmed the Vision models")
        } catch {
            log.error("Warming the Vision models failed: \(error.localizedDescription)")
        }
    }

    /// An image that Vision reads the word "Hello" in.
    ///
    /// Vision loads the model that reads text only after it finds some,
    /// so a blank image would leave that wait for the first photo with text.
    static func warmUpImage() -> CGImage? {
        let context = CGContext(
            data: nil,
            width: 320,
            height: 80,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        guard let context else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        let word = NSAttributedString(string: "Hello", attributes: [.init(kCTFontAttributeName as String): font])
        context.textPosition = CGPoint(x: 20, y: 25)
        CTLineDraw(CTLineCreateWithAttributedString(word), context)
        return context.makeImage()
    }

    /// Work that runs in the background at most once, when the service is first on with full access.
    final class WarmUp: Sendable {
        private let hasStarted = LockedValue(false)

        /// Starts the work, or returns nil if a condition isn't met or the work has already started.
        /// Only a call that meets both conditions uses up the one start.
        @discardableResult
        func startIfNeeded(
            isServiceOn: Bool,
            hasFullAccess: @autoclosure () -> Bool,
            work: @escaping @Sendable () async -> Void
        ) -> Task<Void, Never>? {
            guard isServiceOn, hasFullAccess() else { return nil }
            let isFirst = hasStarted.withLock { hasStarted in
                defer { hasStarted = true }
                return !hasStarted
            }
            guard isFirst else { return nil }
            return Task.detached(priority: .utility, operation: work)
        }
    }

    /// Analyzes several photos, a few at a time, and returns a result for each one, in the order of `ids`.
    ///
    /// A photo that fails gets an error, and so does one that isn't started within `budget`.
    /// Only cancelling the task ends the whole analysis.
    ///
    /// - Parameter analyze: Loads and analyzes the photo with an identifier.
    static func analyses(
        of ids: [String],
        budget: Duration = analyzeBudget,
        analyze: @escaping @Sendable (String) async throws -> Analysis
    ) async throws -> [Result<Analysis, PhotosError>] {
        let deadline = ContinuousClock.now + budget
        return try await withThrowingTaskGroup(of: (Int, Result<Analysis, PhotosError>).self) { group in
            var results = [Result<Analysis, PhotosError>](
                repeating: .failure(.analysisNotStarted(budget)),
                count: ids.count
            )
            for (index, id) in ids.enumerated() {
                if index >= analyzeConcurrency, let (finished, result) = try await group.next() {
                    results[finished] = result
                }
                guard ContinuousClock.now < deadline else { break }
                group.addTask {
                    do {
                        return (index, .success(try await analyze(id)))
                    } catch {
                        try Task.checkCancellation()
                        log.error("Analysis of photo \(index + 1) failed: \(error.localizedDescription)")
                        return (index, .failure(error as? PhotosError ?? .analysisFailed(id, error as NSError)))
                    }
                }
            }
            for try await (finished, result) in group {
                results[finished] = result
            }
            try Task.checkCancellation()
            return results
        }
    }

    private func analyze(_ request: AnalysisRequest) async throws -> Value {
        let assets = visibleAssets(withIDs: request.ids)
        let deadline = ContinuousClock.now + analyzeDeadline
        let requestTimeout = Self.analysisRequestTimeout(photoCount: request.ids.count)
        let results = try await Self.analyses(of: request.ids) { id in
            guard let asset = try assets[id]?.get() else { throw PhotosError.photoNotFound(id) }
            let image: CGImage
            do {
                image = try await Self.requestImage(
                    for: asset,
                    targetSize: Self.targetSize(
                        width: asset.pixelWidth,
                        height: asset.pixelHeight,
                        maxDimension: analyzeDimension
                    ),
                    contentMode: .aspectFit,
                    original: false,
                    timeout: requestTimeout
                )
            } catch PhotosError.timedOut {
                throw PhotosError.analysisDownloadStopped(id, photoCount: request.ids.count)
            }
            return try await Self.visionWork.run(id: id, until: deadline) {
                try await Self.analyze(image, features: request.features)
            }
        }
        let videoIDs = Set(assets.filter { (try? $0.value.get())?.mediaType == .video }.keys)
        return Self.analysisList(ids: request.ids, results: results, videoIDs: videoIDs)
    }

    /// How long PhotoKit has to provide each photo:
    /// longer when every photo starts at once, because a slow one then holds up no other.
    static func analysisRequestTimeout(photoCount: Int) -> Duration {
        photoCount <= analyzeConcurrency ? analyzeBudget : analyzeRequestTimeout
    }

    private static let visionWork = VisionWork(maxRunning: analyzeConcurrency)

    /// Runs Vision analyses for all calls, and stops waiting for one at a deadline.
    ///
    /// Vision can take minutes to prepare a model, longer than a call can wait.
    /// The call cancels the analysis then, but doesn't wait for Vision to notice.
    /// An analysis keeps its place until Vision returns,
    /// so those that nobody waits for never number more than `maxRunning`, however many calls there are.
    final class VisionWork: Sendable {
        private let maxRunning: Int
        private let running = LockedValue(0)

        init(maxRunning: Int) {
            self.maxRunning = maxRunning
        }

        /// Runs `work` when there is a place for it, and returns its result.
        /// At the deadline, or when the caller's task is cancelled, this cancels the work and throws at once.
        func run(
            id: String,
            until deadline: ContinuousClock.Instant,
            work: @escaping @Sendable () async throws -> Analysis
        ) async throws -> Analysis {
            let task = LockedValue<Task<Void, Never>?>(nil)
            do {
                return try await PhotosService.withPhotoKitRequest(
                    id: id,
                    timeout: deadline - .now,
                    start: { finish in
                        let started = Task {
                            do {
                                finish(.success(try await self.runInPlace(work)))
                            } catch {
                                finish(.failure(error))
                            }
                        }
                        task.withLock { $0 = started }
                        return 0
                    },
                    cancel: { _ in task.withLock { $0 }?.cancel() }
                )
            } catch PhotosError.timedOut {
                throw PhotosError.visionNotReady(id)
            }
        }

        private func runInPlace(_ work: @Sendable () async throws -> Analysis) async throws -> Analysis {
            while !takePlace() {
                try await Task.sleep(for: .milliseconds(50))
            }
            defer { running.withLock { $0 -= 1 } }
            try Task.checkCancellation()
            return try await work()
        }

        private func takePlace() -> Bool {
            running.withLock { running in
                guard running < maxRunning else { return false }
                running += 1
                return true
            }
        }
    }

    /// The result of `photos_analyze`, with the properties or the error of each photo.
    static func analysisList(
        ids: [String],
        results: [Result<Analysis, PhotosError>],
        videoIDs: Set<String> = []
    ) -> Value {
        let items = zip(ids, results).map { id, result in
            var item: [String: Value]
            switch result {
            case .success(let analysis):
                item = analysis.properties
                item["@type"] = videoIDs.contains(id) ? "VideoObject" : "ImageObject"
            case .failure(let error):
                item = ["error": .string(error.localizedDescription)]
            }
            item["@id"] = .string(id)
            return Value.object(item)
        }
        return .object([
            "@context": "https://schema.org",
            "@type": "ItemList",
            "numberOfItems": .int(items.count),
            "itemListElement": .array(items),
        ])
    }

    // MARK: - Picker

    struct PickRequest: Equatable {
        var query: String?
        var limit = 1
        var mediaType: MediaType?
    }

    static func pickRequest(from arguments: [String: Value]) throws -> PickRequest {
        var request = PickRequest()
        if let query = try argument("query", in: arguments, as: \.stringValue) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PhotosError.invalidArgument("query must not be empty")
            }
            request.query = trimmed
        }
        if let limit = try argument("limit", in: arguments, as: exactInt) {
            guard limit >= 1 else {
                throw PhotosError.invalidArgument("limit must be a positive integer")
            }
            request.limit = limit
        }
        if let mediaType = try argument("mediaType", in: arguments, as: \.stringValue) {
            guard let parsed = MediaType(rawValue: mediaType) else {
                throw PhotosError.invalidArgument("mediaType must be photo or video")
            }
            request.mediaType = parsed
        }
        return request
    }

    /// The client that asks, as the picker window and its notification name it:
    /// `clientName` after the cleaning that the approval dialog does, because a client can choose its name.
    static func pickerAsker(clientName: String?) -> String {
        let client = ClientName.sanitized(clientName ?? "")
        return client == ClientName.unnamed ? "A client" : client
    }

    /// The picker window's title, which says who asks and for what,
    /// such as "Claude asks for a photo: dog on a beach".
    static func pickerTitle(for request: PickRequest, clientName: String?) -> String {
        let asker = pickerAsker(clientName: clientName)
        let things: String
        switch (request.limit, request.mediaType) {
        case (1, .photo): things = "a photo"
        case (1, .video): things = "a video"
        case (1, nil): things = "a photo or video"
        case (let limit, .photo): things = "up to \(limit) photos"
        case (let limit, .video): things = "up to \(limit) videos"
        case (let limit, nil): things = "up to \(limit) photos or videos"
        }
        let title = "\(asker) asks for \(things)"
        guard let query = request.query else { return title }
        return "\(title): \(query)"
    }

    /// What the user did in the picker.
    enum PickOutcome: Equatable {
        /// The user closed the picker without choosing.
        case cancelled
        /// The local identifiers of the chosen items, in the order chosen,
        /// with nil for an item that the picker gave no identifier for.
        case picked([String?])
    }

    /// The result list of `photos_pick`.
    ///
    /// - Parameter item: Returns the values of the items with identifiers.
    ///   It leaves out an item that is hidden or no longer in the library.
    static func pickedList(_ outcome: PickOutcome, item: ([String]) -> [String: Value]) -> Value {
        var list: [String: Value] = [
            "@context": "https://schema.org",
            "@type": "ItemList",
            "name": "Photos Picker",
        ]
        switch outcome {
        case .cancelled:
            list["numberOfItems"] = .int(0)
            list["itemListElement"] = .array([])
            list["cancelled"] = .bool(true)
        case .picked(let ids):
            let identified: [String] = ids.compactMap { (id: String?) -> String? in id }
            let values: [String: Value] = item(identified)
            var items: [Value] = []
            for case let id? in ids {
                if let value = values[id] {
                    items.append(value)
                }
            }
            list["numberOfItems"] = .int(items.count)
            list["itemListElement"] = .array(items)
            list["cancelled"] = .bool(false)
            let leftOut = ids.count - items.count
            if leftOut > 0 {
                list["description"] = .string(
                    leftOut == 1
                        ? "1 chosen item is hidden or no longer in the library, so it is left out."
                        : "\(leftOut) chosen items are hidden or no longer in the library, so they are left out."
                )
            }
        }
        return .object(list)
    }

    private func pick(_ request: PickRequest, clientName: String?) async throws -> Value {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = request.limit
        configuration.selection = request.limit > 1 ? .ordered : .default
        configuration.preferredAssetRepresentationMode = .current
        switch request.mediaType {
        case .photo: configuration.filter = PHPickerFilter.images
        case .video: configuration.filter = PHPickerFilter.videos
        case nil: configuration.filter = nil
        }
        #if compiler(>=6.4)
            if #available(macOS 27, *), let query = request.query {
                configuration.searchText = PHPickerSearchText(query)
            }
        #endif

        let outcome = try await Picker.pick(
            configuration: configuration,
            title: Self.pickerTitle(for: request, clientName: clientName),
            clientName: clientName,
            timeout: pickTimeout
        )
        return Self.pickedList(outcome) { ids in
            var values: [String: Value] = [:]
            for case let (id, .success(asset)) in visibleAssets(withIDs: ids) {
                values[id] = Self.value(
                    of: asset,
                    metadata: Self.metadata(of: asset, resource: Self.primaryResource(of: asset))
                )
            }
            return values
        }
    }

    /// Shows the system photo picker in a window, one at a time, and waits for the user.
    ///
    /// The picker does not tell its delegate when its window closes,
    /// so closing the window counts as a cancel.
    @MainActor
    final class Picker: NSObject, PHPickerViewControllerDelegate, NSWindowDelegate {
        private static var current: Picker?

        private let window: NSWindow
        private var continuation: CheckedContinuation<PickOutcome, Error>?
        private var timeoutTask: Task<Void, Never>?
        private var isFinished = false

        /// Shows a picker and returns what the user does,
        /// or throws if another picker is open, the time runs out, or the task is cancelled.
        static func pick(
            configuration: PHPickerConfiguration,
            title: String,
            clientName: String?,
            timeout: Duration
        ) async throws -> PickOutcome {
            guard current == nil else {
                throw PhotosError.pickerOpen
            }
            try Task.checkCancellation()
            let picker = Picker(configuration: configuration, title: title)
            current = picker
            defer { current = nil }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    picker.continuation = continuation
                    picker.show(title: title, clientName: clientName)
                    picker.timeoutTask = Task { [weak picker] in
                        do {
                            try await Task.sleep(for: timeout)
                        } catch {
                            return
                        }
                        picker?.finish(.failure(PhotosError.pickerTimedOut(timeout)))
                    }
                }
            } onCancel: {
                Task { @MainActor in picker.finish(.failure(CancellationError())) }
            }
        }

        private init(configuration: PHPickerConfiguration, title: String) {
            let controller = PHPickerViewController(configuration: configuration)
            window = NSWindow(contentViewController: controller)
            super.init()
            controller.delegate = self
            window.title = title
            window.styleMask = [.titled, .closable, .resizable]
            window.setContentSize(NSSize(width: 800, height: 600))
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.delegate = self
        }

        private func show(title: String, clientName: String?) {
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)

            // If the window still opens behind the frontmost app,
            // bring it forward without activation and tell the user where it is.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.isFinished, !(NSApp.isActive && self.window.isKeyWindow) else { return }
                self.window.orderFrontRegardless()
                Self.notify(title: title, clientName: clientName)
            }
        }

        private static func notify(title: String, clientName: String?) {
            let content = UNMutableNotificationContent()
            content.title = "\(pickerAsker(clientName: clientName)) asks for photos"
            content.body = "Choose in the iMCP window \"\(title)\"."
            let request = UNNotificationRequest(
                identifier: "photos-pick-\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    log.error("Failed to send the photo picker notification: \(error.localizedDescription)")
                }
            }
        }

        /// Closes the window and resumes the call with the first result; later results are ignored.
        private func finish(_ result: Result<PickOutcome, Error>) {
            guard !isFinished else { return }
            isFinished = true
            timeoutTask?.cancel()
            timeoutTask = nil
            window.delegate = nil
            (window.contentViewController as? PHPickerViewController)?.delegate = nil
            window.close()
            window.contentViewController = nil
            let continuation = self.continuation
            self.continuation = nil
            continuation?.resume(with: result)
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            finish(.success(results.isEmpty ? .cancelled : .picked(results.map(\.assetIdentifier))))
        }

        func windowWillClose(_ notification: Notification) {
            finish(.success(.cancelled))
        }
    }

    // MARK: - PhotoKit Requests

    /// Renders an asset's image, downloading it from iCloud when needed.
    static func requestImage(
        for asset: PHAsset,
        targetSize: CGSize,
        contentMode: PHImageContentMode,
        original: Bool,
        timeout: Duration = requestTimeout
    ) async throws -> CGImage {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.version = original ? .original : .current
        let manager = PHImageManager.default()
        let id = asset.localIdentifier
        return try await withPhotoKitRequest(
            id: id,
            timeout: timeout,
            start: { finish in
                manager.requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: contentMode,
                    options: options
                ) { image, info in
                    if (info?[PHImageResultIsDegradedKey] as? NSNumber)?.boolValue == true {
                        return
                    }
                    if let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        finish(.success(cgImage))
                    } else {
                        finish(.failure(PhotosError.failure(id, info: info)))
                    }
                }
            },
            cancel: manager.cancelImageRequest
        )
    }

    /// The data of an asset's current image file, as Photos stores it, and its type.
    private static func requestImageData(for asset: PHAsset) async throws -> (Data, String?) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.version = .current
        let manager = PHImageManager.default()
        let id = asset.localIdentifier
        return try await withPhotoKitRequest(
            id: id,
            start: { finish in
                manager.requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in
                    if let data {
                        finish(.success((data, uti)))
                    } else {
                        finish(.failure(PhotosError.failure(id, info: info)))
                    }
                }
            },
            cancel: manager.cancelImageRequest
        )
    }

    /// Writes a resource's data to a new reference file, and returns the file's URL.
    ///
    /// This uses `requestData` with a file handle rather than `writeData(for:toFile:options:)`,
    /// because only `requestData` returns a request that a timeout can cancel.
    /// The file is removed if any step fails after its creation.
    private static func writeResource(
        _ resource: PHAssetResource,
        of asset: PHAsset,
        pathExtension: String
    ) async throws -> URL {
        let connectionID = ToolCallContext.connectionID
        let url = try referenceFiles.create(pathExtension: pathExtension, for: connectionID)
        do {
            let handle = try FileHandle(forWritingTo: url)
            do {
                try await writeResource(resource, of: asset, to: handle)
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try referenceFiles.finish(url, for: connectionID)
            return url
        } catch {
            referenceFiles.discard(url)
            throw error
        }
    }

    private static func writeResource(
        _ resource: PHAssetResource,
        of asset: PHAsset,
        to handle: FileHandle
    ) async throws {
        let writeError = LockedValue<Error?>(nil)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let manager = PHAssetResourceManager.default()
        let id = asset.localIdentifier
        let _: Void = try await withPhotoKitRequest(
            id: id,
            start: { finish in
                manager.requestData(
                    for: resource,
                    options: options,
                    dataReceivedHandler: { data in
                        do {
                            try handle.write(contentsOf: data)
                        } catch {
                            writeError.withLock { $0 = $0 ?? error }
                        }
                    },
                    completionHandler: { error in
                        if let error = error ?? writeError.withLock({ $0 }) {
                            finish(.failure(PhotosError.failure(id, error: error)))
                        } else {
                            finish(.success(()))
                        }
                    }
                )
            },
            cancel: manager.cancelDataRequest
        )
    }

    /// Runs a PhotoKit request, or other work that calls back once, and cancels it after a timeout
    /// or when the task is cancelled.
    ///
    /// - Parameters:
    ///   - start: Starts the request with a callback for its result, and returns the request's ID.
    ///   - cancel: Cancels the request with an ID.
    static func withPhotoKitRequest<T>(
        id: String,
        timeout: Duration = requestTimeout,
        start: (@escaping @Sendable (Result<T, Error>) -> Void) -> Int32,
        cancel: @escaping (Int32) -> Void
    ) async throws -> T {
        let pending = PendingRequest<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.setContinuation(continuation)
                let requestID = start { result in pending.finish(result) }
                pending.setRequestID(requestID, cancel: cancel)
                pending.setTimeoutTask(
                    Task {
                        do {
                            try await Task.sleep(for: timeout)
                        } catch {
                            return
                        }
                        pending.finish(.failure(PhotosError.timedOut(id)), cancelsRequest: true)
                    }
                )
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()), cancelsRequest: true)
        }
    }

    /// A PhotoKit request's continuation, which the first result resumes.
    ///
    /// A result can arrive before the continuation is set, when PhotoKit calls back
    /// before it returns the request ID; the request keeps that result until the continuation takes it.
    /// A cancellation can arrive before the request ID is set; the request is cancelled when the ID arrives.
    /// Later results are ignored.
    final class PendingRequest<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var earlyResult: Result<T, Error>?
        private var isFinished = false
        private var requestID: Int32?
        private var cancel: ((Int32) -> Void)?
        private var cancelsRequest = false
        private var timeoutTask: Task<Void, Never>?

        /// Whether the request still holds a result that no continuation has taken.
        var holdsResult: Bool {
            lock.withLock { earlyResult != nil }
        }

        /// Whether the request still holds a timeout task.
        var holdsTimeoutTask: Bool {
            lock.withLock { timeoutTask != nil }
        }

        func setContinuation(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            if let result = earlyResult {
                earlyResult = nil
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func setRequestID(_ requestID: Int32, cancel: @escaping (Int32) -> Void) {
            lock.lock()
            let shouldCancel = isFinished && cancelsRequest
            if !isFinished {
                self.requestID = requestID
                self.cancel = cancel
            }
            lock.unlock()
            if shouldCancel {
                cancel(requestID)
            }
        }

        /// Keeps a timeout task until the request finishes, or cancels it if the request already has.
        func setTimeoutTask(_ task: Task<Void, Never>) {
            lock.lock()
            if isFinished {
                lock.unlock()
                task.cancel()
            } else {
                timeoutTask = task
                lock.unlock()
            }
        }

        /// Resumes the continuation with the first result, cancels the timeout,
        /// and cancels the request if asked.
        func finish(_ result: Result<T, Error>, cancelsRequest: Bool = false) {
            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            isFinished = true
            self.cancelsRequest = cancelsRequest
            let continuation = self.continuation
            self.continuation = nil
            if continuation == nil {
                earlyResult = result
            }
            let requestID = self.requestID
            let cancel = self.cancel
            self.cancel = nil
            let timeoutTask = self.timeoutTask
            self.timeoutTask = nil
            lock.unlock()

            timeoutTask?.cancel()
            if cancelsRequest, let requestID, let cancel {
                cancel(requestID)
            }
            continuation?.resume(with: result)
        }
    }

    // MARK: - Encoding

    /// Draws an image into an sRGB bitmap on white, which drops its metadata and alpha channel.
    static func sRGBImage(_ image: CGImage) throws -> CGImage {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else {
            throw PhotosError.encodingFailed
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        guard let result = context.makeImage() else {
            throw PhotosError.encodingFailed
        }
        return result
    }

    /// Encodes an image's pixels as a JPEG, with no location or other metadata from the source photo.
    ///
    /// ImageIO still writes a small Exif segment with the color space and dimensions.
    static func jpegData(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        else {
            throw PhotosError.encodingFailed
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else {
            throw PhotosError.encodingFailed
        }
        return data as Data
    }

    // MARK: - Contact Sheets

    enum ContactSheet {
        static let thumbnailSize = 240
        static let labelHeight = 34
        static let padding = 8

        /// The number of columns for a number of thumbnails: about as many as rows.
        static func columns(for count: Int) -> Int {
            max(1, Int(Double(count).squareRoot().rounded(.up)))
        }

        /// Draws thumbnails in a grid, each under a label with its position, starting at 1.
        /// A missing thumbnail leaves its cell empty but labeled.
        static func render(_ thumbnails: [CGImage?]) throws -> CGImage {
            let columns = columns(for: thumbnails.count)
            let rows = (thumbnails.count + columns - 1) / columns
            let cellWidth = thumbnailSize + padding
            let cellHeight = labelHeight + thumbnailSize + padding
            let width = columns * cellWidth + padding
            let height = rows * cellHeight + padding
            guard
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            else {
                throw PhotosError.encodingFailed
            }
            context.setFillColor(CGColor(gray: 0.12, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let labelFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 26, nil)
            let noteFont = CTFontCreateUIFontForLanguage(.system, 18, nil)
            for (index, thumbnail) in thumbnails.enumerated() {
                let column = index % columns
                let row = index / columns
                // Core Graphics puts the origin at the bottom left.
                let left = padding + column * cellWidth
                let top = height - padding - row * cellHeight
                let imageRect = CGRect(
                    x: left,
                    y: top - labelHeight - thumbnailSize,
                    width: thumbnailSize,
                    height: thumbnailSize
                )

                context.setFillColor(CGColor(gray: 0.2, alpha: 1))
                context.fill(imageRect)
                if let thumbnail {
                    context.draw(thumbnail, in: aspectFitRect(for: thumbnail, in: imageRect))
                } else {
                    // Say why the cell is empty, so that it does not look like a dark photo.
                    let line = try line("Not available", font: noteFont, gray: 0.75)
                    // The image bounds include the context's text position, so measure from the origin.
                    context.textPosition = .zero
                    let bounds = CTLineGetImageBounds(line, context)
                    context.textPosition = CGPoint(
                        x: imageRect.midX - bounds.width / 2 - bounds.minX,
                        y: imageRect.midY - bounds.height / 2 - bounds.minY
                    )
                    CTLineDraw(line, context)
                }

                context.textPosition = CGPoint(x: CGFloat(left + 2), y: CGFloat(top - labelHeight + 8))
                CTLineDraw(try line("\(index + 1)", font: labelFont, gray: 1), context)
            }

            guard let image = context.makeImage() else {
                throw PhotosError.encodingFailed
            }
            return image
        }

        private static func line(_ string: String, font: CTFont?, gray: CGFloat) throws -> CTLine {
            let attributes: [CFString: Any] = [
                kCTFontAttributeName: font as Any,
                kCTForegroundColorAttributeName: CGColor(gray: gray, alpha: 1),
            ]
            guard let text = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary) else {
                throw PhotosError.encodingFailed
            }
            return CTLineCreateWithAttributedString(text)
        }

        static func aspectFitRect(for image: CGImage, in rect: CGRect) -> CGRect {
            guard image.width > 0, image.height > 0 else { return rect }
            let scale = min(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            return CGRect(
                x: rect.midX - size.width / 2,
                y: rect.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }

        /// Encodes a sheet as a JPEG, lowering the quality until it fits the size limit.
        static func jpegData(_ image: CGImage) throws -> Data {
            var data = Data()
            for quality in [jpegQuality, 0.65, 0.5, 0.35] {
                data = try PhotosService.jpegData(image, quality: quality)
                if data.count <= maxContactSheetBytes {
                    break
                }
            }
            return data
        }
    }

    // MARK: - Saving

    /// The types of file that `photos_save` gives to Photos, told apart by their first bytes.
    enum SaveFormat: String, CaseIterable, Equatable, Sendable {
        case jpeg, png, gif, tiff, heic, heif, mov, mp4, m4v

        /// How many bytes at the start of a file ``detect(_:)`` reads.
        static let headerLength = 64

        var isVideo: Bool { [.mov, .mp4, .m4v].contains(self) }

        /// The extensions of a file of this type; iMCP gives a file the first one.
        var pathExtensions: [String] {
            switch self {
            case .jpeg: ["jpg", "jpeg", "jpe"]
            case .png: ["png"]
            case .gif: ["gif"]
            case .tiff: ["tiff", "tif"]
            case .heic: ["heic"]
            case .heif: ["heif", "hif"]
            case .mov: ["mov", "qt"]
            case .mp4: ["mp4"]
            case .m4v: ["m4v"]
            }
        }

        var mimeType: String {
            switch self {
            case .jpeg: "image/jpeg"
            case .png: "image/png"
            case .gif: "image/gif"
            case .tiff: "image/tiff"
            case .heic: "image/heic"
            case .heif: "image/heif"
            case .mov: "video/quicktime"
            case .mp4: "video/mp4"
            case .m4v: "video/x-m4v"
            }
        }

        /// The brands of an ISO base media file (`ftyp`) for each type.
        /// AVIF also uses `mif1`, so its brands are checked first and refused.
        private static let avifBrands: Set<String> = ["avif", "avis"]
        private static let heicBrands: Set<String> = ["heic", "heix", "heim", "heis", "hevc", "hevx"]
        private static let heifBrands: Set<String> = ["mif1", "msf1", "heif"]
        private static let m4vBrands: Set<String> = ["M4V ", "M4VH", "M4VP"]
        private static let mp4Brands: Set<String> = [
            "isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "mmp4", "MSNV", "XAVC",
        ]
        /// The major brands of MPEG-4 audio, which also lists video brands as compatible.
        private static let audioBrands: Set<String> = ["M4A ", "M4B ", "M4P "]
        /// The atoms that a QuickTime movie without an `ftyp` atom can start with.
        private static let quickTimeAtoms: Set<String> = ["moov", "mdat", "wide", "free"]

        /// The type of a file from its first bytes, or nil for a type that Photos doesn't get from iMCP.
        static func detect(_ header: Data) -> SaveFormat? {
            let bytes = [UInt8](header.prefix(headerLength))
            func starts(with prefix: [UInt8]) -> Bool { bytes.starts(with: prefix) }
            func fourCC(at offset: Int) -> String? {
                guard offset + 4 <= bytes.count else { return nil }
                let code = bytes[offset ..< offset + 4]
                guard code.allSatisfy({ (0x20 ... 0x7E).contains($0) }) else { return nil }
                return String(decoding: code, as: UTF8.self)
            }

            if starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
            if starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
            if starts(with: Array("GIF87a".utf8)) || starts(with: Array("GIF89a".utf8)) { return .gif }
            if starts(with: [0x49, 0x49, 0x2A, 0x00]) || starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }

            guard let atom = fourCC(at: 4) else { return nil }
            if quickTimeAtoms.contains(atom) { return .mov }
            guard atom == "ftyp", let major = fourCC(at: 8) else { return nil }
            // The box's size is its first four bytes, big-endian; compatible brands follow the minor version.
            let size = bytes[0 ..< 4].reduce(0) { $0 << 8 | Int($1) }
            let compatible = stride(from: 16, to: min(size, bytes.count), by: 4).compactMap(fourCC(at:))
            let brands = Set([major] + compatible)

            if !brands.isDisjoint(with: avifBrands) || audioBrands.contains(major) { return nil }
            if !brands.isDisjoint(with: heicBrands) { return .heic }
            if !brands.isDisjoint(with: heifBrands) { return .heif }
            if major == "qt  " { return .mov }
            if m4vBrands.contains(major) { return .m4v }
            if mp4Brands.contains(major) { return .mp4 }
            if brands.contains("qt  ") { return .mov }
            if !brands.isDisjoint(with: mp4Brands) { return .mp4 }
            return nil
        }
    }

    struct Coordinate: Equatable, Sendable {
        var latitude: Double
        var longitude: Double
    }

    struct SaveRequest: Equatable, Sendable {
        enum Source: Equatable, Sendable {
            /// The file's content, decoded from base64.
            case data(Data)
            /// A path in a folder shared with the Files service.
            case path(String)
        }

        var source: Source
        var filename: String?
        var creationDate: Date?
        var location: Coordinate?
    }

    static func saveRequest(from arguments: [String: Value]) throws -> SaveRequest {
        let data = try saveData(in: arguments)
        let path = try argument("path", in: arguments, as: \.stringValue)
        let source: SaveRequest.Source
        switch (data, path) {
        case (let data?, nil):
            source = .data(data)
        case (nil, let path?):
            guard !path.isEmpty else {
                throw PhotosError.invalidArgument("path must not be empty")
            }
            source = .path(path)
        case (nil, nil):
            throw PhotosError.invalidArgument(
                "give data, the file in base64, or path, a file in a folder shared with the Files service"
            )
        case (_?, _?):
            throw PhotosError.invalidArgument("give data or path, not both")
        }

        var request = SaveRequest(source: source)
        if let filename = try argument("filename", in: arguments, as: \.stringValue) {
            let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("/") else {
                throw PhotosError.invalidArgument("filename must be a file name, without \"/\"")
            }
            request.filename = trimmed
        }
        if let date = try argument("dateCreated", in: arguments, as: \.stringValue) {
            guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: date) else {
                throw PhotosError.invalidArgument("dateCreated must be an ISO 8601 date")
            }
            request.creationDate = Calendar.current.normalizedStartDate(
                from: parsed.date,
                isDateOnly: parsed.isDateOnly
            )
        }
        if let location = try argument("location", in: arguments, as: \.objectValue) {
            let unknown = Set(location.keys).subtracting(["latitude", "longitude"])
            guard unknown.isEmpty else {
                throw PhotosError.invalidArgument(
                    "location has unknown properties: \(unknown.sorted().joined(separator: ", "))"
                )
            }
            request.location = Coordinate(
                latitude: try coordinate("latitude", of: "location", in: location, within: -90 ... 90),
                longitude: try coordinate("longitude", of: "location", in: location, within: -180 ... 180)
            )
        }
        return request
    }

    /// The `data` argument, decoded and checked, or nil if it is absent.
    ///
    /// The MCP SDK decodes a JSON string that is a valid data URL as `Value.data`,
    /// and leaves other strings, such as plain base64, as `Value.string`,
    /// so `data` can arrive as either.
    static func saveData(in arguments: [String: Value]) throws -> Data? {
        switch arguments["data"] {
        case nil, .null?:
            return nil
        case .string(let text)?:
            return try saveData(fromBase64: text)
        case .data(_, let data)?:
            return try checkedSaveData(data)
        default:
            throw PhotosError.invalidArgument("data must be a string of base64, or a data URL")
        }
    }

    /// Decodes `data`, which is base64 or a data URL with base64 content,
    /// and checks that it is within ``maxSaveDataBytes``.
    static func saveData(fromBase64 text: String) throws -> Data {
        var encoded = Substring(text)
        if encoded.hasPrefix("data:") {
            guard let comma = encoded.firstIndex(of: ","), encoded[..<comma].hasSuffix(";base64") else {
                throw PhotosError.invalidArgument(
                    "a data URL in data must have base64 content, such as \"data:image/png;base64,iVBORw0KGgo...\""
                )
            }
            encoded = encoded[encoded.index(after: comma)...]
        }
        // Base64 can be wrapped onto lines, so whitespace is removed; any other character is an error.
        let characters = encoded.utf8.filter { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
        guard let data = Data(base64Encoded: Data(characters)) else {
            throw PhotosError.invalidArgument("data must be the file's content in base64")
        }
        return try checkedSaveData(data)
    }

    /// Checks that decoded data is not empty and is within ``maxSaveDataBytes``.
    private static func checkedSaveData(_ data: Data) throws -> Data {
        guard !data.isEmpty else {
            throw PhotosError.invalidArgument("data must be the file's content in base64")
        }
        guard data.count <= maxSaveDataBytes else {
            throw PhotosError.dataTooLarge(data.count)
        }
        return data
    }

    /// The file name for Photos to keep: `name` with an extension that matches the content.
    static func originalFilename(_ name: String?, format: SaveFormat) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let text = name as NSString
        if format.pathExtensions.contains(text.pathExtension.lowercased()) { return name }
        let base = text.pathExtension.isEmpty ? name : text.deletingPathExtension
        return "\(base).\(format.pathExtensions[0])"
    }

    /// A copy of the file to save, in iMCP's temporary folder.
    struct StagedFile: Equatable, Sendable {
        var url: URL
        var format: SaveFormat
        var size: Int
        /// The name of the file that `path` named, or nil for `data`.
        var sourceName: String?
    }

    /// The folder for the copies that `photos_save` gives to PhotoKit.
    static let saveStagingDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhotosSave", isDirectory: true)

    /// Whether the Files service is on, as iMCP's menu stores it.
    static var isFilesServiceOn: Bool {
        UserDefaults.standard.bool(forKey: FilesService.enabledKey)
    }

    /// Checks the file's type and copies it to a new file in `directory`, named with the type's extension,
    /// so that PhotoKit reads the type that iMCP checked and never the client's file.
    ///
    /// A path's file is read as ``withSharedFile(_:files:isFilesServiceOn:_:)`` does.
    /// The copy is removed if anything fails; after success, the caller removes it.
    /// `isCancelled` is checked before each part of a file that is copied from a path,
    /// so that a cancelled call stops a long copy with `CancellationError`.
    static func stage(
        _ source: SaveRequest.Source,
        in directory: URL,
        files: any FilesRootProviding,
        isFilesServiceOn: Bool,
        isCancelled: () -> Bool = { false }
    ) throws -> StagedFile {
        switch source {
        case .data(let data):
            guard let format = SaveFormat.detect(data) else { throw PhotosError.unsupportedFileType }
            let url = try newStagingFile(format, in: directory)
            do {
                try data.write(to: url)
            } catch {
                removeStagedFile(url)
                throw error
            }
            return StagedFile(url: url, format: format, size: data.count)

        case .path(let path):
            return try withSharedFile(path, files: files, isFilesServiceOn: isFilesServiceOn) { input, name in
                let header = try input.read(upToCount: SaveFormat.headerLength) ?? Data()
                guard let format = SaveFormat.detect(header) else { throw PhotosError.unsupportedFileType }
                let url = try newStagingFile(format, in: directory)
                do {
                    let output = try FileHandle(forWritingTo: url)
                    defer { try? output.close() }
                    try output.write(contentsOf: header)
                    var size = header.count
                    while true {
                        if isCancelled() { throw CancellationError() }
                        guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                        try output.write(contentsOf: chunk)
                        size += chunk.count
                    }
                    return StagedFile(url: url, format: format, size: size, sourceName: name)
                } catch {
                    removeStagedFile(url)
                    throw error
                }
            }
        }
    }

    /// Runs `body` with the file at `path` in a shared folder, and with the file's name.
    ///
    /// The path goes through the Files service's rules, and the file is read through a descriptor
    /// that `FilesDirectory` opened without following links, while the shared folders are open.
    static func withSharedFile<T>(
        _ path: String,
        files: any FilesRootProviding,
        isFilesServiceOn: Bool,
        _ body: (_ input: FileHandle, _ name: String) throws -> T
    ) throws -> T {
        guard isFilesServiceOn else { throw PhotosError.filesServiceOff }
        return try files.withAccess { access in
            guard !access.roots.isEmpty else { throw PhotosError.noSharedFolders }
            let file = try access.resolve(path)
            guard !file.isRoot, let name = file.canonicalComponents.last else {
                throw FilesError.notAFile(file.displayPath)
            }
            let parent = try FilesDirectory.openParent(of: file)
            let descriptor = try parent.openFile(name, flags: O_RDONLY, displayPath: file.displayPath)
            let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? input.close() }
            return try body(input, name)
        }
    }

    private static func newStagingFile(_ format: SaveFormat, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(format.pathExtensions[0])
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw PhotosError.fileNotWritten(url.path)
        }
        return url
    }

    static func removeStagedFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            log.error("Failed to remove the Photos file to save at \(url.path): \(error.localizedDescription)")
        }
    }

    /// Copies the file with ``stage(_:in:files:isFilesServiceOn:isCancelled:)``, runs `submit` with the copy,
    /// and removes the copy in every case.
    ///
    /// The copy runs in its own task, which a cancelled call cancels.
    /// That task runs on the cooperative thread pool like the caller,
    /// so a long copy keeps one of its threads busy until the copy ends or stops at a cancellation check.
    /// A copy can take a while, so right before `submit`,
    /// a cancelled call and "Allow tools that make changes" are checked again,
    /// and `submit` doesn't run if the call was cancelled or the setting was turned off.
    static func withStagedFile<T>(
        _ source: SaveRequest.Source,
        in directory: URL,
        files: any FilesRootProviding,
        isFilesServiceOn: Bool,
        areWritesEnabled: () -> Bool,
        submit: (StagedFile) async throws -> T
    ) async throws -> T {
        let copy = Task.detached {
            try Self.stage(
                source,
                in: directory,
                files: files,
                isFilesServiceOn: isFilesServiceOn,
                isCancelled: { Task.isCancelled }
            )
        }
        let file = try await withTaskCancellationHandler {
            try await copy.value
        } onCancel: {
            copy.cancel()
        }
        // PhotoKit copies the file into the library, so the copy goes whether or not the save succeeds.
        // `shouldMoveFile` would save that copy, but nothing says that it works from a sandboxed app's
        // temporary folder, and a failed move would leave the file behind.
        defer { removeStagedFile(file.url) }

        try Task.checkCancellation()
        guard areWritesEnabled() else { throw WritesDisabledError(tool: "photos_save") }
        return try await submit(file)
    }

    private func save(_ request: SaveRequest) async throws -> Value {
        try await Self.withStagedFile(
            request.source,
            in: Self.saveStagingDirectory,
            files: FilesRootStore.shared,
            isFilesServiceOn: Self.isFilesServiceOn,
            areWritesEnabled: { self.areWritesEnabled() }
        ) { file in
            try await Self.createAsset(from: file, for: request)
        }
    }

    /// Adds the staged file to the library, and returns the new item as `photos_fetch` does.
    private static func createAsset(from file: StagedFile, for request: SaveRequest) async throws -> Value {
        let filename = originalFilename(request.filename ?? file.sourceName, format: file.format)
        let createdID = LockedValue<String?>(nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let creation = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                creation.addResource(with: file.format.isVideo ? .video : .photo, fileURL: file.url, options: options)
                if let date = request.creationDate {
                    creation.creationDate = date
                }
                if let location = request.location {
                    creation.location = CLLocation(latitude: location.latitude, longitude: location.longitude)
                }
                createdID.withLock { $0 = creation.placeholderForCreatedAsset?.localIdentifier }
            }
        } catch {
            throw PhotosError.saveFailed(file.format, error.localizedDescription)
        }
        log.info("Saved a \(file.format.rawValue) file of \(file.size) bytes to Photos")

        // PhotoKit declares the placeholder optional. Without it the save still succeeded,
        // so the result says so instead of an error that would make a client save the file again.
        let id = createdID.withLock { $0 }
        let item = id.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject }.map {
            value(of: $0, metadata: metadata(of: $0, resource: primaryResource(of: $0)))
        }
        return saveResult(item: item?.objectValue, id: id, file: file, filename: filename)
    }

    static let unresolvedSavedItem =
        "The file was saved to Photos, but PhotoKit did not give its identifier. Use photos_fetch to find it by its creation date, which can be dateCreated or the date in the file rather than the time of saving; don't save the file again."

    /// The result of a save that succeeded: the new item as `photos_fetch` returns it,
    /// with what iMCP knows of the file for anything the item lacks.
    ///
    /// - Parameters:
    ///   - item: The item as `photos_fetch` returns it, or nil if it could not be fetched.
    ///   - id: The new item's local identifier, or nil if PhotoKit did not give one.
    static func saveResult(item: [String: Value]?, id: String?, file: StagedFile, filename: String?) -> Value {
        var object = item ?? ["@type": file.format.isVideo ? "VideoObject" : "ImageObject"]
        object["@context"] = "https://schema.org"
        if let id {
            object["@id"] = .string(id)
        } else {
            object["description"] = .string(unresolvedSavedItem)
        }
        if object["name"] == nil, let filename {
            object["name"] = .string(filename)
        }
        if object["encodingFormat"] == nil {
            object["encodingFormat"] = .string(file.format.mimeType)
        }
        if object["contentSize"] == nil {
            object["contentSize"] = .int(file.size)
        }
        return .object(object)
    }

    // MARK: - Reference Files

    /// The image files that tools return by reference, in the app's `Library/Caches/Photos` folder.
    static let referenceFiles = ReferenceFiles(
        root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Photos", isDirectory: true)
    )

    /// The files that tools write for clients to read, in one folder for each connection.
    ///
    /// The server cancels a tool call when its connection closes, but does not wait for the call to end,
    /// so a call can finish writing after the connection's folder is removed.
    /// One lock covers the record of closed connections, the decision to write or keep a file,
    /// and the removal of a folder, so that a close and a write cannot interleave:
    /// a write for a closed connection is refused,
    /// and a streamed file that is complete after the close is removed.
    final class ReferenceFiles: @unchecked Sendable {
        let root: URL
        private let lock = NSLock()
        private var closedConnections: Set<UUID> = []

        init(root: URL) {
            self.root = root
        }

        /// The folder for the files of a connection.
        /// Calls outside a client connection use a folder that is removed at launch.
        func directory(for connectionID: UUID?) -> URL {
            root.appendingPathComponent(connectionID?.uuidString ?? "Unattributed", isDirectory: true)
        }

        /// Writes data to a new file for a connection.
        func write(_ data: Data, pathExtension: String, for connectionID: UUID?) throws -> URL {
            try withLock {
                let url = try createFileLocked(pathExtension: pathExtension, for: connectionID)
                do {
                    try data.write(to: url)
                } catch {
                    removeItem(at: url)
                    throw error
                }
                return url
            }
        }

        /// Creates an empty file for a connection, for data that arrives in parts.
        /// Call ``finish(_:for:)`` when the data is complete, or ``discard(_:)`` when it fails.
        func create(pathExtension: String, for connectionID: UUID?) throws -> URL {
            try withLock { try createFileLocked(pathExtension: pathExtension, for: connectionID) }
        }

        /// Keeps a file that ``create(pathExtension:for:)`` made,
        /// or removes it and throws if its connection closed while it was written.
        func finish(_ url: URL, for connectionID: UUID?) throws {
            try withLock {
                if let connectionID, closedConnections.contains(connectionID) {
                    removeItem(at: url)
                    throw PhotosError.connectionClosed
                }
            }
        }

        /// Removes a file whose write failed.
        func discard(_ url: URL) {
            withLock { removeItem(at: url) }
        }

        /// Records that a connection closed, and removes its files.
        func close(_ connectionID: UUID) {
            withLock {
                closedConnections.insert(connectionID)
                removeItem(at: directory(for: connectionID))
            }
        }

        /// Removes every file, which no client can still be reading at launch.
        func removeAll() {
            withLock { removeItem(at: root) }
        }

        private func createFileLocked(pathExtension: String, for connectionID: UUID?) throws -> URL {
            if let connectionID, closedConnections.contains(connectionID) {
                throw PhotosError.connectionClosed
            }
            let directory = directory(for: connectionID)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(pathExtension)
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw PhotosError.fileNotWritten(url.path)
            }
            return url
        }

        private func withLock<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body()
        }

        private func removeItem(at url: URL) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                return
            } catch {
                log.error("Failed to remove Photos files at \(url.path): \(error.localizedDescription)")
            }
        }
    }

    private static func writeReferenceFile(_ data: Data, pathExtension: String) throws -> URL {
        try referenceFiles.write(data, pathExtension: pathExtension, for: ToolCallContext.connectionID)
    }

    private static func referenceValue(
        id: String?,
        url: URL,
        encodingFormat: String?,
        size: Int?,
        width: Int?,
        height: Int?
    ) -> Value {
        var object: [String: Value] = [
            "@context": "https://schema.org",
            "@type": "ImageObject",
            "contentUrl": .string(url.absoluteString),
        ]
        if let id {
            object["@id"] = .string(id)
        }
        if let encodingFormat {
            object["encodingFormat"] = .string(encodingFormat)
        }
        if let size {
            object["contentSize"] = .int(size)
        }
        if let width {
            object["width"] = .int(width)
        }
        if let height {
            object["height"] = .int(height)
        }
        return .object(object)
    }

    /// Removes the files that tools wrote for a connection that closed,
    /// and refuses later writes for it.
    static func removeReferenceFiles(for connectionID: UUID) {
        referenceFiles.close(connectionID)
    }

    /// Removes every file that tools wrote, which no client can still be reading at launch.
    static func removeAllReferenceFiles() {
        referenceFiles.removeAll()
    }

    // MARK: - Arguments

    /// Returns an optional argument, or throws if it is present with the wrong type.
    private static func argument<T>(
        _ name: String,
        in arguments: [String: Value],
        as transform: (Value) -> T?
    ) throws -> T? {
        guard let value = arguments[name], !value.isNull else { return nil }
        guard let result = transform(value) else {
            throw PhotosError.invalidArgument("\(name) has the wrong type")
        }
        return result
    }

    /// The integer value of an integer or whole-number argument.
    private static func exactInt(_ value: Value) -> Int? {
        switch value {
        case .int(let value): value
        case .double(let value): Int(exactly: value)
        default: nil
        }
    }

    private static func number(_ value: Value) -> Double? {
        switch value {
        case .int(let value): Double(value)
        case .double(let value): value.isFinite ? value : nil
        default: nil
        }
    }

    // MARK: - Errors

    // The server reports a tool's error by its `errorDescription`,
    // and each error describes itself with the same message.
    enum PhotosError: ClientReadableError, CustomStringConvertible {
        case accessDenied
        case invalidArgument(String)
        case queryNeedsMacOS27
        case albumNotFound(String)
        case albumIsFolder(String)
        case ambiguousAlbum(String, [String])
        case folderNotFound(String)
        case folderIsAlbum(String)
        case ambiguousFolder(String, [String])
        case photoNotFound(String)
        case contactSheetPhotoNotFound(String, position: Int)
        case noImageFile(String)
        case inICloud(String)
        case requestFailed(String, String?)
        case timedOut(String)
        case analysisNotStarted(Duration)
        case analysisDownloadStopped(String, photoCount: Int)
        case visionNotReady(String)
        case analysisFailed(String, NSError)
        case encodingFailed
        case fileNotWritten(String)
        case connectionClosed
        case pickerOpen
        case pickerTimedOut(Duration)
        case dataTooLarge(Int)
        case unsupportedFileType
        case filesServiceOff
        case noSharedFolders
        case saveFailed(SaveFormat, String)

        static func failure(_ id: String, info: [AnyHashable: Any]?) -> PhotosError {
            let error = info?[PHImageErrorKey] as? Error
            let isInCloud = (info?[PHImageResultIsInCloudKey] as? NSNumber)?.boolValue == true
            if isInCloud {
                return .inICloud(id)
            }
            if let error {
                return failure(id, error: error)
            }
            return .requestFailed(id, nil)
        }

        static func failure(_ id: String, error: Error) -> PhotosError {
            if (error as NSError).domain == NSURLErrorDomain {
                return .inICloud(id)
            }
            return .requestFailed(id, error.localizedDescription)
        }

        var description: String { localizedDescription }

        var errorDescription: String? {
            switch self {
            case .accessDenied:
                return
                    "iMCP does not have access to Photos; allow it in System Settings > Privacy & Security > Photos, then switch Photos off and on in the iMCP menu"
            case .invalidArgument(let message):
                return "Invalid argument: \(message)"
            case .queryNeedsMacOS27:
                return
                    "query needs macOS 27 or later, which provides captions, keywords, and file names; remove query to fetch without it"
            case .albumNotFound(let album):
                return
                    "No album has the identifier or name \(album); call photos_albums_list with query set to part of its name to find it"
            case .albumIsFolder(let album):
                return
                    "\(album) is a folder; call photos_albums_list with folder set to it to see the albums in it"
            case .ambiguousAlbum(let album, let ids):
                return "Several albums are named \(album); give one of their @id values: \(ids.joined(separator: ", "))"
            case .folderNotFound(let folder):
                return
                    "No folder has the identifier or name \(folder); call photos_albums_list to see the top-level folders, or with query set to part of its name to find it"
            case .folderIsAlbum(let folder):
                return
                    "\(folder) is an album, not a folder; call photos_fetch with album set to it to fetch its photos"
            case .ambiguousFolder(let folder, let ids):
                return
                    "Several folders are named \(folder); give one of their @id values: \(ids.joined(separator: ", "))"
            case .photoNotFound(let id):
                return "No photo or video has the identifier \(id)"
            case .contactSheetPhotoNotFound(let id, let position):
                return "No photo or video has the identifier \(id), at position \(position) in ids"
            case .noImageFile(let id):
                return "The photo with identifier \(id) has no original image file"
            case .inICloud(let id):
                return
                    "The photo with identifier \(id) is in iCloud and could not be downloaded; check that the Mac is online and try again"
            case .requestFailed(let id, let message):
                return "Photos could not provide the photo with identifier \(id)"
                    + (message.map { ": \($0)" } ?? "")
            case .timedOut(let id):
                return
                    "Photos did not provide the photo with identifier \(id) in time; it may still be downloading from iCloud, so try again"
            case .analysisNotStarted(let budget):
                return
                    "Not analyzed, because photos_analyze starts no photo after \(budget.components.seconds) seconds; call it again with the ids that have this error"
            case .analysisDownloadStopped(let id, let photoCount):
                // A call with few photos already waited as long as photos_analyze does.
                let advice =
                    photoCount > analyzeConcurrency
                    ? "call photos_analyze again with at most \(analyzeConcurrency) ids, which waits longer for each one, or get the photo with photo_image_fetch"
                    : "get the photo with photo_image_fetch, which waits longer"
                return
                    "Photos did not provide the photo with identifier \(id) in time, so its download from iCloud was stopped; \(advice)"
            case .visionNotReady(let id):
                return
                    "The photo with identifier \(id) is not analyzed yet, because Vision is still preparing its models on this Mac; call photos_analyze again with this id in a minute"
            case .analysisFailed(let id, let error):
                // Vision's own message is only logged, because it isn't written for clients.
                return "Vision could not analyze the photo with identifier \(id) (\(error.domain) \(error.code))"
            case .encodingFailed:
                return "The image could not be encoded"
            case .connectionClosed:
                return "The client connection closed before the file was written"
            case .fileNotWritten(let path):
                return "The file at \(path) could not be written"
            case .pickerOpen:
                return
                    "The photo picker is already open for another photos_pick call; wait for that call to finish, then try again"
            case .pickerTimedOut(let timeout):
                return
                    "The user did not choose in the photo picker within \(timeout.components.seconds) seconds, so it closed; ask the user before you call photos_pick again"
            case .dataTooLarge(let size):
                return
                    "data is \(size) bytes after decoding, over the \(maxSaveDataBytes) bytes that photos_save takes as data; save the file in a folder shared with the Files service and pass its path instead. Nothing was saved."
            case .unsupportedFileType:
                return
                    "The file is not a type that photos_save saves: JPEG, PNG, GIF, TIFF, HEIC, or HEIF images, or MOV, MP4, or M4V videos. The type is read from the content, not the file name, so check that the file is complete. Nothing was saved."
            case .filesServiceOff:
                return
                    "path is a file in a folder shared with the Files service, and the Files service is off in iMCP. Ask the person to turn on Files and share the folder that holds the file, or pass the file as data instead. Nothing was saved."
            case .noSharedFolders:
                return
                    "path is a file in a folder shared with the Files service, and no shared folder is available. Ask the person to add the folder that holds the file in iMCP's Files settings, or pass the file as data instead. Nothing was saved."
            case .saveFailed(let format, let message):
                return
                    "Photos did not save the \(format.rawValue.uppercased()) file: \(message). Photos may not accept this file, or the file may be damaged."
            }
        }
    }
}

/// A value that a lock protects, for callbacks on PhotoKit's queues.
private final class LockedValue<Wrapped>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Wrapped

    init(_ value: Wrapped) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Wrapped) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
