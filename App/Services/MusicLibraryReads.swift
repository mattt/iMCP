import Foundation
import MCP

// The Music tools that read playlists, folders and the library.

extension MusicService {
    @ToolBuilder var musicLibraryReadTools: [Tool] {
        Tool(
            name: "music_playlists_list",
            description:
                "List every playlist and folder in the user's Music library, including the ones inside folders, with each one's ID, kind (user, smart, folder or system), number of tracks, and parentID, the folder it is in. Pass an ID to music_playlist_tracks to read a playlist's tracks; music_folders_list shows the folders as a tree. Without the Media & Apple Music permission, the list comes from the Music app, which needs Automation permission and can leave out playlists inside folders, and music_folders_list and music_library_tracks don't work.",
            inputSchema: .object(properties: [:], additionalProperties: false),
            annotations: .init(title: "List Playlists", readOnlyHint: true, openWorldHint: false)
        ) { _ in
            guard let snapshot = try? await MusicLibraryIndex.read() else {
                return try await self.fetchPlaylistsByScript()
            }
            return snapshot.playlists.map {
                MusicPlaylist(
                    id: $0.id,
                    name: $0.name,
                    kind: $0.kind,
                    trackCount: $0.trackIDs.count,
                    parentID: $0.parentID
                )
            }
        }

        Tool(
            name: "music_folders_list",
            description:
                "List the user's playlist folders as a tree: each folder's ID and name, the playlists in it (ID, name, kind, track count) and the folders inside it. Playlists at the top level are under topLevelPlaylists.",
            inputSchema: .object(properties: [:], additionalProperties: false),
            annotations: .init(title: "List Playlist Folders", readOnlyHint: true, openWorldHint: false)
        ) { _ in
            try await MusicLibraryIndex.read().folderTree
        }

        Tool(
            name: "music_playlist_tracks",
            description:
                "Get the tracks of a playlist in the user's Music library, in playlist order, one page at a time. Each track has its ID, name, artist, album, duration, exact Apple Music catalogID, dateAdded (to the library, ISO 8601), contentRating (explicit or clean) and inLibrary (false for a song that is only in playlists). Without the Media & Apple Music permission, catalogID, dateAdded, contentRating and inLibrary are missing. The result includes the playlist's total track count and nextOffset; pass nextOffset as offset to get the next page, until it is null.",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID, from music_playlists_list"),
                    "limit": .integer(
                        description: "Maximum number of tracks to return",
                        default: .int(defaultPlaylistTrackLimit),
                        minimum: 1,
                        maximum: maximumPlaylistTrackLimit
                    ),
                    "offset": .integer(
                        description: "Number of tracks to skip from the start of the playlist",
                        default: 0,
                        minimum: 0
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(title: "Get Playlist Tracks", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            let id = try Self.playlistID(from: arguments["id"])
            let (offset, limit) = try Self.playlistTrackPage(from: arguments)
            var page = try await self.fetchPlaylistTracks(id: id, offset: offset, limit: limit)
            if let snapshot = try? await MusicLibraryIndex.read() {
                page.tracks = page.tracks.map { $0.adding(snapshot.tracks[$0.id]) }
            }
            return page
        }

        Tool(
            name: "music_library_tracks",
            description:
                "List the songs in the user's Music library, newest first, with filters. Each track has its ID, name, artist, album, genre, dateAdded (ISO 8601), exact Apple Music catalogID, contentRating (explicit, clean, or null), explicit (true or false), inLibrary, and playlists: the playlists the user filled that it is in (smart playlists are left out). Songs that are only in playlists are left out unless includePlaylistOnly is true. Text filters match any part, ignoring case. The result includes the number of matching songs and nextOffset; pass nextOffset as offset to get the next page, until it is null.",
            inputSchema: .object(
                properties: [
                    "addedAfter": .string(description: "Only songs added at or after this time, ISO 8601"),
                    "addedBefore": .string(description: "Only songs added before this time, ISO 8601"),
                    "artist": .string(description: "Only songs whose artist contains this text"),
                    "album": .string(description: "Only songs whose album contains this text"),
                    "genre": .string(description: "Only songs whose genre contains this text"),
                    "name": .string(description: "Only songs whose title contains this text"),
                    "catalogIDs": .array(
                        description: "Only songs with these exact catalog IDs",
                        items: .string(),
                        maxItems: MusicLibraryQuery.maximumCatalogIDs
                    ),
                    "explicit": .boolean(description: "Only explicit songs (true) or only songs that aren't (false)"),
                    "includePlaylistOnly": .boolean(
                        description: "Also list songs that are in playlists but not in the library",
                        default: false
                    ),
                    "limit": .integer(
                        description: "Maximum number of songs to return",
                        default: .int(MusicLibraryQuery.defaultLimit),
                        minimum: 1,
                        maximum: MusicLibraryQuery.maximumLimit
                    ),
                    "offset": .integer(description: "Number of matching songs to skip", default: 0, minimum: 0),
                ],
                additionalProperties: false
            ),
            annotations: .init(title: "List Library Songs", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            let query = try MusicLibraryQuery(arguments)
            return query.page(of: try await MusicLibraryIndex.read())
        }
    }
}

extension MusicPlaylistTrack {
    /// The track with what the library knows about it and Music's scripting doesn't.
    func adding(_ info: MusicLibrarySnapshot.Track?) -> Self {
        guard let info else { return self }
        var track = self
        track.catalogID = info.catalogID
        track.dateAdded = info.dateAdded.map { ISO8601DateFormatter().string(from: $0) }
        track.contentRating = info.contentRating
        track.inLibrary = info.inLibrary
        return track
    }
}

extension MusicLibrarySnapshot {
    /// The answer of `music_folders_list`. Playlists that Music manages itself are left out.
    var folderTree: Value {
        let shown = playlists.filter { $0.kind != "system" }
        func entry(_ playlist: Playlist) -> Value {
            [
                "id": .string(playlist.id), "name": .string(playlist.name), "kind": .string(playlist.kind),
                "trackCount": .int(playlist.trackIDs.count),
            ]
        }
        func folder(_ playlist: Playlist) -> Value {
            let children = shown.filter { $0.parentID == playlist.id }
            return [
                "id": .string(playlist.id), "name": .string(playlist.name),
                "parentID": playlist.parentID.map(Value.string) ?? .null,
                "playlists": .array(children.filter { $0.kind != "folder" }.map(entry)),
                "folders": .array(children.filter { $0.kind == "folder" }.map(folder)),
            ]
        }
        let top = shown.filter { $0.parentID == nil }
        return [
            "folders": .array(top.filter { $0.kind == "folder" }.map(folder)),
            "topLevelPlaylists": .array(top.filter { $0.kind != "folder" }.map(entry)),
        ]
    }
}

/// The filters and page of one `music_library_tracks` call.
struct MusicLibraryQuery {
    static let defaultLimit = 100
    static let maximumLimit = 1000
    static let maximumCatalogIDs = 500

    private var after: Date?
    private var before: Date?
    private var artist: String?
    private var album: String?
    private var genre: String?
    private var name: String?
    private var catalogIDs: Set<String> = []
    private var explicit: Bool?
    private var includePlaylistOnly = false
    private(set) var limit = defaultLimit
    private(set) var offset = 0

    init(_ arguments: [String: Value]) throws {
        func present(_ key: String) -> Value? {
            guard let value = arguments[key], !value.isNull else { return Optional.none }
            return value
        }
        func text(_ key: String) throws -> String? {
            guard let value = present(key) else { return nil }
            guard let text = value.stringValue else { throw MusicLibraryError.invalid("\(key) must be a string") }
            return text.isEmpty ? nil : text
        }
        func date(_ key: String) throws -> Date? {
            guard let raw = try text(key) else { return nil }
            guard let date = Self.date(fromISO8601String: raw) else {
                throw MusicLibraryError.invalid("\(key) must be an ISO 8601 date or time")
            }
            return date
        }
        func flag(_ key: String) throws -> Bool? {
            guard let value = present(key) else { return nil }
            guard let flag = value.boolValue else { throw MusicLibraryError.invalid("\(key) must be true or false") }
            return flag
        }
        after = try date("addedAfter")
        before = try date("addedBefore")
        artist = try text("artist")
        album = try text("album")
        genre = try text("genre")
        name = try text("name")
        catalogIDs = try Self.catalogIDs(from: arguments["catalogIDs"])
        explicit = try flag("explicit")
        includePlaylistOnly = try flag("includePlaylistOnly") ?? false
        if let value = present("limit") {
            guard let limit = MusicService.exactInt(from: value), (1 ... Self.maximumLimit).contains(limit) else {
                throw MusicLibraryError.invalid("limit must be an integer from 1 to \(Self.maximumLimit)")
            }
            self.limit = limit
        }
        if let value = present("offset") {
            guard let offset = MusicService.exactInt(from: value), offset >= 0 else {
                throw MusicLibraryError.invalid("offset must be a non-negative integer")
            }
            self.offset = offset
        }
        guard offset <= Int.max - limit else {
            throw MusicLibraryError.invalid("offset is too large for the requested limit")
        }
    }

    /// Checks a list of Apple Music catalog song IDs, as music_catalog_search returns them:
    /// up to ``maximumCatalogIDs`` IDs made of digits. Repeats count toward the limit and are merged.
    /// Absent or null is no IDs.
    static func catalogIDs(from value: Value?) throws -> Set<String> {
        guard let value, !value.isNull else { return [] }
        guard let items = value.arrayValue else {
            throw MusicLibraryError.invalid("catalogIDs must be an array of catalog song IDs")
        }
        guard items.count <= maximumCatalogIDs else {
            throw MusicLibraryError.invalid("catalogIDs can have at most \(maximumCatalogIDs) IDs")
        }
        var ids: Set<String> = []
        for item in items {
            guard let id = item.stringValue?.trimmingCharacters(in: .whitespaces), isCatalogID(id) else {
                throw MusicLibraryError.invalid(
                    "each catalog ID must be a song's numeric ID, as music_catalog_search returns it for type song"
                )
            }
            ids.insert(id)
        }
        return ids
    }

    /// Reads an `addedAfter` or `addedBefore` date.
    ///
    /// `ISO8601DateFormatter` reads February 30 as March 2
    /// and ignores text after a time with a time zone,
    /// so this accepts only a string that is a date or time from start to end,
    /// with a day that is on the calendar and a time and offset that are in range.
    static func date(fromISO8601String string: String) -> Date? {
        let pattern =
            #/([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.[0-9]+)?)?(?:\x20?(?:[Zz]|[+-]([0-9]{2})(?::?([0-9]{2}))?))?)?/#
        guard let match = string.wholeMatch(of: pattern) else { return nil }
        let (_, year, month, day, hour, minute, second, offsetHours, offsetMinutes) = match.output
        func number(_ field: Substring?) -> Int? { field.flatMap { Int($0) } }
        let calendarDay = DateComponents(year: number(year), month: number(month), day: number(day))
        guard calendarDay.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        // Hour 24 is the end of the day, and `lenientDate` refuses it with any minute or second after that.
        for (field, limit) in [(hour, 25), (minute, 60), (second, 60), (offsetHours, 24), (offsetMinutes, 60)] {
            if let value = number(field), value >= limit { return nil }
        }
        return ISO8601DateFormatter.lenientDate(fromISO8601String: string)
    }

    static func isCatalogID(_ id: String) -> Bool {
        (1 ... 20).contains(id.count) && id.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private func matches(_ track: MusicLibrarySnapshot.Track) -> Bool {
        func contains(_ field: String, _ wanted: String?) -> Bool {
            wanted.map(field.localizedCaseInsensitiveContains) ?? true
        }
        if track.mediaKind != .song { return false }
        if !includePlaylistOnly, !track.inLibrary { return false }
        if let after, (track.dateAdded ?? .distantPast) < after { return false }
        if let before, (track.dateAdded ?? .distantFuture) >= before { return false }
        if !catalogIDs.isEmpty, !(track.catalogID.map(catalogIDs.contains) ?? false) { return false }
        if let explicit, explicit != (track.contentRating == "explicit") { return false }
        return contains(track.artist, artist) && contains(track.album, album)
            && contains(track.genre, genre) && contains(track.name, name)
    }

    /// The matching songs of this page, newest first.
    func page(of snapshot: MusicLibrarySnapshot) -> Value {
        let memberships = snapshot.memberships
        let formatter = ISO8601DateFormatter()
        let matching = snapshot.tracks.values.filter(matches)
            .sorted { ($0.dateAdded ?? .distantPast, $0.id) > ($1.dateAdded ?? .distantPast, $1.id) }
        let tracks = matching.dropFirst(offset).prefix(limit).map { track -> Value in
            [
                "id": .string(track.id), "name": .string(track.name), "artist": .string(track.artist),
                "album": .string(track.album), "genre": .string(track.genre),
                "dateAdded": track.dateAdded.map { .string(formatter.string(from: $0)) } ?? .null,
                "catalogID": track.catalogID.map(Value.string) ?? .null,
                "contentRating": track.contentRating.map(Value.string) ?? .null,
                "explicit": .bool(track.contentRating == "explicit"),
                "inLibrary": .bool(track.inLibrary),
                "playlists": .array(
                    (memberships[track.id] ?? []).map { ["id": .string($0.id), "name": .string($0.name)] }
                ),
            ]
        }
        let next = offset + limit
        return [
            "total": .int(matching.count),
            "offset": .int(offset),
            "nextOffset": next < matching.count ? .int(next) : .null,
            "libraryTrackCount": .int(snapshot.tracks.values.count { $0.mediaKind == .song && $0.inLibrary }),
            "tracks": .array(tracks),
        ]
    }
}
