import Foundation
import MusicKit
import OSLog

private let log = Logger.service("music")
private let defaultSearchLimit = 10
private let artworkSize = 512
private let defaultPlaylistTrackLimit = 100
private let maximumPlaylistTrackLimit = 500

/// Reads and controls the Music app, searches the Apple Music catalog,
/// and (when the person allows it) adds catalog items to the Music library.
///
/// The tools that change things, `music_control` and `music_library_add`,
/// follow the service's "Allow tools that make changes" setting.
/// It starts on, because `music_control` came before the setting existed.
/// `music_library_add` only adds to the library;
/// it uses the Apple Music API through MusicKit,
/// because `MusicLibrary.add(_:)` is unavailable on macOS.
final class MusicService: Service {
    static let shared = MusicService()

    var isActivated: Bool {
        get async {
            return MusicAuthorization.currentStatus == .authorized
        }
    }

    /// Asks for Apple Music access when someone turns on the service.
    ///
    /// Only the catalog tools, `music_catalog_search` and `music_library_add`, use MusicKit.
    /// The playback tools send Apple events to Music,
    /// and macOS asks for Automation permission the first time they do.
    /// A MusicKit denial therefore leaves the service on with only the playback tools working.
    func activate() async throws {
        let status = await MusicAuthorization.request()
        if status != .authorized {
            log.notice("Apple Music access not authorized; catalog tools are unavailable")
        }
    }

    var tools: [Tool] {
        Tool(
            name: "music_now_playing",
            description: "Get currently playing track info from Music app",
            inputSchema: .object(
                properties: [:],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Now Playing",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            return try await self.fetchNowPlaying()
        }

        Tool(
            name: "music_control",
            description: "Control Music app playback using a single action parameter",
            inputSchema: .object(
                properties: [
                    "action": .string(
                        enum: ControlAction.allCases.map { .string($0.rawValue) }
                    ),
                    "position": .number(
                        description:
                            "Playback position in seconds (for seek). Clamped to the current track's duration, or to 86400 seconds when the duration is unknown."
                    ),
                ],
                required: ["action"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Control Playback",
                readOnlyHint: false,
                openWorldHint: false
            )
        ) { arguments in
            guard let actionRaw = arguments["action"]?.stringValue,
                let action = ControlAction(rawValue: actionRaw)
            else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid action"]
                )
            }

            var position: Double?
            if let value = arguments["position"], !value.isNull {
                guard let parsed = Double(value), parsed.isFinite else {
                    throw NSError(
                        domain: "MusicServiceError",
                        code: 11,
                        userInfo: [
                            NSLocalizedDescriptionKey: "Position must be a finite number"
                        ]
                    )
                }
                position = parsed
            }

            try await self.performControlAction(action, position: position)
            return true
        }

        Tool(
            name: "music_catalog_search",
            description:
                "Search the Apple Music catalog. To add a song, album, playlist, or music video to the user's library, pass its id and type to music_library_add, if that tool is available.",
            inputSchema: .object(
                properties: [
                    "term": .string(description: "Search term"),
                    "types": .array(
                        description:
                            "Catalog types to include. Omit to search songs, albums, artists, and playlists.",
                        items: .string(
                            enum: CatalogSearchType.allCases.map { .string($0.rawValue) }
                        ),
                        minItems: 1
                    ),
                    "limit": .integer(
                        description: "Maximum results per type",
                        default: .int(defaultSearchLimit),
                        minimum: 1,
                        maximum: 50
                    ),
                    "offset": .integer(
                        description: "Offset into the results",
                        minimum: 0
                    ),
                    "includeTopResults": .boolean(
                        description: "Include top results in the response",
                        default: false
                    ),
                ],
                required: ["term"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Search Apple Music Catalog",
                readOnlyHint: true,
                openWorldHint: true
            )
        ) { arguments in
            try await self.authorizeCatalogAccess()
            return try await self.searchCatalog(with: arguments)
        }

        Tool(
            name: "music_playlists_list",
            description:
                "List the playlists in the user's Music library, with each playlist's ID, kind, and number of tracks. Pass an ID to music_playlist_tracks to read a playlist's tracks.",
            inputSchema: .object(
                properties: [:],
                additionalProperties: false
            ),
            annotations: .init(
                title: "List Playlists",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { _ in
            return try await self.fetchPlaylists()
        }

        Tool(
            name: "music_playlist_tracks",
            description:
                "Get the tracks of a playlist in the user's Music library, in playlist order, one page at a time. The result includes the playlist's total track count and nextOffset; pass nextOffset as offset to get the next page, until it is null.",
            inputSchema: .object(
                properties: [
                    "id": .string(
                        description: "The playlist's ID, from music_playlists_list"
                    ),
                    "limit": .integer(
                        description: "Maximum number of tracks to return",
                        default: .int(defaultPlaylistTrackLimit),
                        minimum: 1,
                        maximum: 500
                    ),
                    "offset": .integer(
                        description: "Number of tracks to skip from the start of the playlist",
                        default: .int(0),
                        minimum: 0
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Get Playlist Tracks",
                readOnlyHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let id = try Self.playlistID(from: arguments["id"])
            let (offset, limit) = try Self.playlistTrackPage(from: arguments)
            return try await self.fetchPlaylistTracks(id: id, offset: offset, limit: limit)
        }

        Tool(
            name: "music_library_add",
            description: """
                Add Apple Music catalog items to the user's Music library. \
                Pass the id and type of each item as music_catalog_search returns them; \
                songs, albums, playlists, and music videos can be added. \
                Returns one result for each item, in order, with status added, alreadyInLibrary, failed, unconfirmed, or notSent, \
                and the item's title and artist when Apple Music returns them. \
                added means Apple Music accepted the request; the item can take a moment to appear in the library. \
                failed means Apple Music refused the item or the request was never sent, \
                such as when the item couldn't be looked up in the catalog, so nothing was added. \
                unconfirmed means the outcome is unknown, such as after a timeout or a server error, \
                so the item may or may not have been added; calling again is safe. \
                notSent means the call stopped before sending the item, \
                because it was cancelled or "Allow tools that make changes" was turned off. \
                Adding an item that is already in the library changes nothing. \
                Needs an Apple Music subscription with Sync Library on. \
                Allowed only while "Allow tools that make changes" is on in iMCP's Music settings.
                """,
            inputSchema: .object(
                properties: [
                    "items": .array(
                        description: "The catalog items to add, 1 to \(maximumLibraryAddItems)",
                        items: .object(
                            properties: [
                                "id": .string(
                                    description:
                                        "The item's catalog ID, from music_catalog_search, of at most \(maximumCatalogIDLength) characters",
                                    minLength: 1,
                                    maxLength: maximumCatalogIDLength
                                ),
                                "type": .string(
                                    description: "The item's type, from music_catalog_search",
                                    enum: LibraryAddType.allCases.map { .string($0.rawValue) }
                                ),
                            ],
                            required: ["id", "type"],
                            additionalProperties: false
                        ),
                        minItems: 1,
                        maxItems: maximumLibraryAddItems
                    )
                ],
                required: ["items"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Add to Library",
                readOnlyHint: false,
                destructiveHint: false,
                idempotentHint: true,
                openWorldHint: true
            )
        ) { arguments in
            // `Service.call` refuses the call first; this keeps the tool safe where it is called directly.
            guard self.areWritesEnabled() else { throw WritesDisabledError(tool: "music_library_add") }
            let requests = try Self.libraryAddRequests(from: arguments["items"])
            // The errors for the entries say more than an authorization or account error would.
            if let results = Self.resultsWithoutValidItems(requests) { return results }
            try await self.authorizeCatalogAccess()
            try await self.requireLibraryAddAccount()
            return await Self.addToLibrary(requests, using: self.libraryAddClient)
        }
    }
}

private enum ControlAction: String, CaseIterable {
    case play
    case pause
    case playpause
    case next
    case previous
    case stop
    case seek
}

extension MusicService {
    /// The latest seek position, in seconds, when the current track's duration is unknown.
    static let maximumSeekPosition: Double = 86_400

    /// Bounds a requested seek position to the playable range.
    ///
    /// - Parameters:
    ///   - position: The requested position in seconds.
    ///   - duration: The current track's duration in seconds, if known.
    /// - Returns: The position clamped to zero and to the track's duration,
    ///   or to ``maximumSeekPosition`` when the duration is unknown.
    /// - Throws: An error when `position` isn't finite.
    static func seekPosition(_ position: Double, duration: Double?) throws -> Double {
        guard position.isFinite else {
            throw NSError(
                domain: "MusicServiceError",
                code: 11,
                userInfo: [NSLocalizedDescriptionKey: "Position must be a finite number"]
            )
        }

        var upperBound = maximumSeekPosition
        if let duration, duration.isFinite, duration > 0 {
            upperBound = min(duration, maximumSeekPosition)
        }
        return min(max(position, 0), upperBound)
    }

    /// The script for a seek.
    ///
    /// It reads the current track's duration and sets the position in one script.
    /// Scripts run one at a time on iMCP's queue,
    /// so no other iMCP script can run between the two.
    /// They are still separate Apple events,
    /// and Music can move to another track between them on its own.
    /// The position is clamped to zero and ``maximumSeekPosition`` here,
    /// and to the track's duration in the script when Music knows it.
    ///
    /// - Throws: An error when `position` isn't finite.
    static func seekScript(position: Double) throws -> String {
        let position = try seekPosition(position, duration: nil)
        return """
            tell application "Music"
                set targetPosition to \(appleScriptNumber(position))
                try
                    set trackDuration to duration of current track
                    if trackDuration > 0 and targetPosition > trackDuration then set targetPosition to trackDuration
                end try
                set player position to targetPosition
            end tell
            """
    }

    /// Formats a finite number as an AppleScript real literal.
    ///
    /// The result uses plain decimal notation with a period as the separator,
    /// whatever the user's locale, and never uses exponent notation.
    static func appleScriptNumber(_ value: Double) -> String {
        // Avoid writing negative zero as "-0.000".
        let value = value == 0 ? 0 : value
        return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    enum CatalogSearchType: String, CaseIterable {
        case songs
        case albums
        case artists
        case playlists
        case musicVideos
        case stations
        case topResults

        /// The types to search when a request doesn't list any.
        static let defaultTypes: [CatalogSearchType] = [.songs, .albums, .artists, .playlists]

        /// The MusicKit type to search, or `nil` for top results,
        /// which are a request option rather than a type.
        var searchableType: (any MusicCatalogSearchable.Type)? {
            switch self {
            case .songs: return Song.self
            case .albums: return Album.self
            case .artists: return Artist.self
            case .playlists: return Playlist.self
            case .musicVideos: return MusicVideo.self
            case .stations: return Station.self
            case .topResults: return nil
            }
        }
    }

    /// Parses the `types` argument of `music_catalog_search`.
    ///
    /// - Returns: The requested types,
    ///   or `nil` when the argument is absent or null to select the default types.
    /// - Throws: An error when the value isn't an array of known types,
    ///   or when it's an empty array.
    static func requestedSearchTypes(from value: Value?) throws -> [CatalogSearchType]? {
        guard let value, !value.isNull else {
            return nil
        }

        let expected = CatalogSearchType.allCases.map(\.rawValue).joined(separator: ", ")
        guard let rawTypes = value.arrayValue else {
            throw NSError(
                domain: "MusicServiceError",
                code: 12,
                userInfo: [
                    NSLocalizedDescriptionKey: "Types must be an array of catalog types"
                ]
            )
        }

        guard !rawTypes.isEmpty else {
            throw NSError(
                domain: "MusicServiceError",
                code: 12,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Types must not be empty. List one or more of: \(expected), or omit types to search songs, albums, artists, and playlists."
                ]
            )
        }

        return try rawTypes.map { rawType in
            guard let name = rawType.stringValue,
                let type = CatalogSearchType(rawValue: name)
            else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 12,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Unknown catalog type. Expected one of: \(expected)"
                    ]
                )
            }
            return type
        }
    }

    /// Separates requested types into the types to search and the top results option.
    ///
    /// `nil` selects the default types.
    /// A request for only top results also searches the default types,
    /// because a catalog search needs at least one type.
    static func resolveSearchTypes(
        from requestedTypes: [CatalogSearchType]?
    ) -> (types: [CatalogSearchType], includeTopResults: Bool) {
        guard let requestedTypes else {
            return (CatalogSearchType.defaultTypes, false)
        }

        var types: [CatalogSearchType] = []
        for type in requestedTypes where type != .topResults && !types.contains(type) {
            types.append(type)
        }
        if types.isEmpty {
            types = CatalogSearchType.defaultTypes
        }

        return (types, requestedTypes.contains(.topResults))
    }
}

private struct MusicCatalogResult: Encodable {
    let id: String
    let type: String
    let title: String
    let artistName: String?
    let url: URL?
    let artworkURL: URL?
}

extension MusicService {
    /// Checks MusicKit authorization before a catalog request.
    ///
    /// This asks the user only when they haven't yet decided,
    /// so later calls don't show a prompt.
    private func authorizeCatalogAccess() async throws {
        var status = MusicAuthorization.currentStatus
        if status == .notDetermined {
            status = await MusicAuthorization.request()
        }

        guard status == .authorized else {
            throw NSError(
                domain: "MusicServiceError",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Apple Music access not authorized. Allow iMCP in System Settings > Privacy & Security > Media & Apple Music."
                ]
            )
        }
    }

    /// Runs a script that sends Apple events to Music, off the main thread.
    private func executeAppleScript(_ source: String) async throws -> NSAppleEventDescriptor {
        do {
            return try await NSAppleScript.execute(source)
        } catch let error as NSAppleScript.ExecutionError {
            if error.number == Int(errAEEventNotPermitted) {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 4,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Not authorized to send Apple events to Music. Enable iMCP in System Settings > Privacy & Security > Automation."
                    ]
                )
            }
            throw NSError(
                domain: "MusicServiceError",
                code: 8,
                userInfo: [NSLocalizedDescriptionKey: error.message]
            )
        }
    }

    private func listItems(from descriptor: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        guard descriptor.descriptorType == typeAEList, descriptor.numberOfItems > 0 else {
            return []
        }

        return (1 ... descriptor.numberOfItems).compactMap { index in
            descriptor.atIndex(index)
        }
    }

    private func fetchNowPlaying() async throws -> [String: Value] {
        let script = """
            tell application "Music"
                if player state is stopped then
                    return {"stopped", "", "", "", 0, 0}
                else
                    set trackName to name of current track
                    set trackArtist to artist of current track
                    set trackAlbum to album of current track
                    set trackDuration to duration of current track
                    set trackPosition to player position
                    return {player state as string, trackName, trackArtist, trackAlbum, trackDuration, trackPosition}
                end if
            end tell
            """

        let descriptor = try await executeAppleScript(script)
        let items = listItems(from: descriptor)
        guard items.count >= 6 else {
            throw NSError(
                domain: "MusicServiceError",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected Music app response"]
            )
        }

        let state = items[0].stringValue ?? "stopped"
        let title = items[1].stringValue ?? ""
        let artist = items[2].stringValue ?? ""
        let album = items[3].stringValue ?? ""
        let duration = items[4].doubleValue
        let position = items[5].doubleValue

        return [
            "state": .string(state),
            "title": .string(title),
            "artist": .string(artist),
            "album": .string(album),
            "duration": .double(duration),
            "position": .double(position),
        ]
    }

    private func performControlAction(_ action: ControlAction, position: Double?) async throws {
        let script: String
        switch action {
        case .play:
            script = "tell application \"Music\" to play"
        case .pause:
            script = "tell application \"Music\" to pause"
        case .playpause:
            script = "tell application \"Music\" to playpause"
        case .next:
            script = "tell application \"Music\" to next track"
        case .previous:
            script = "tell application \"Music\" to previous track"
        case .stop:
            script = "tell application \"Music\" to stop"
        case .seek:
            guard let position else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Seek position required"]
                )
            }
            script = try Self.seekScript(position: position)
        }

        log.debug("Executing Music control action: \(action.rawValue)")
        _ = try await executeAppleScript(script)
    }

    private func searchCatalog(with arguments: [String: Value]) async throws -> [MusicCatalogResult] {
        guard let term = arguments["term"]?.stringValue, !term.isEmpty else {
            throw NSError(
                domain: "MusicServiceError",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "Search term is required"]
            )
        }

        let requestedTypes = try Self.requestedSearchTypes(from: arguments["types"])
        let (types, typesIncludeTopResults) = Self.resolveSearchTypes(from: requestedTypes)

        let includeTopResults: Bool
        if let value = arguments["includeTopResults"], !value.isNull {
            guard let flag = value.boolValue else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 13,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Include top results must be a boolean"
                    ]
                )
            }
            includeTopResults = flag
        } else {
            includeTopResults = false
        }

        var request = MusicCatalogSearchRequest(
            term: term,
            types: types.compactMap(\.searchableType)
        )
        request.includeTopResults = includeTopResults || typesIncludeTopResults

        if let value = arguments["limit"], !value.isNull {
            guard let limit = Self.exactInt(from: value), (1 ... 50).contains(limit) else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 9,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Limit must be an integer between 1 and 50"
                    ]
                )
            }
            request.limit = limit
        } else {
            request.limit = defaultSearchLimit
        }

        if let value = arguments["offset"], !value.isNull {
            guard let offset = Self.exactInt(from: value), offset >= 0 else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 10,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Offset must be a non-negative integer"
                    ]
                )
            }
            request.offset = offset
        }

        let response = try await request.response()
        var results: [MusicCatalogResult] = []

        if request.includeTopResults {
            for result in response.topResults {
                results.append(contentsOf: mapTopResult(result))
            }
        }

        results.append(
            contentsOf: response.songs.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "song",
                    title: $0.title,
                    artistName: $0.artistName,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        results.append(
            contentsOf: response.albums.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "album",
                    title: $0.title,
                    artistName: $0.artistName,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        results.append(
            contentsOf: response.artists.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "artist",
                    title: $0.name,
                    artistName: nil,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        results.append(
            contentsOf: response.playlists.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "playlist",
                    title: $0.name,
                    artistName: $0.curatorName,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        results.append(
            contentsOf: response.musicVideos.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "musicVideo",
                    title: $0.title,
                    artistName: $0.artistName,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        results.append(
            contentsOf: response.stations.map {
                MusicCatalogResult(
                    id: $0.id.rawValue,
                    type: "station",
                    title: $0.name,
                    artistName: nil,
                    url: $0.url,
                    artworkURL: $0.artwork?.url(width: artworkSize, height: artworkSize)
                )
            }
        )

        return results
    }

    /// Returns the integer value of an integer or whole-number argument.
    ///
    /// Numeric strings are rejected so runtime behavior matches the integer schema.
    static func exactInt(from value: Value) -> Int? {
        switch value {
        case .int(let value):
            return value
        case .double(let value):
            return Int(exactly: value)
        default:
            return nil
        }
    }

    private func mapTopResult(
        _ result: MusicCatalogSearchResponse.TopResult
    ) -> [MusicCatalogResult] {
        switch result {
        case .song(let song):
            return [
                MusicCatalogResult(
                    id: song.id.rawValue,
                    type: "song",
                    title: song.title,
                    artistName: song.artistName,
                    url: song.url,
                    artworkURL: song.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .album(let album):
            return [
                MusicCatalogResult(
                    id: album.id.rawValue,
                    type: "album",
                    title: album.title,
                    artistName: album.artistName,
                    url: album.url,
                    artworkURL: album.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .artist(let artist):
            return [
                MusicCatalogResult(
                    id: artist.id.rawValue,
                    type: "artist",
                    title: artist.name,
                    artistName: nil,
                    url: artist.url,
                    artworkURL: artist.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .playlist(let playlist):
            return [
                MusicCatalogResult(
                    id: playlist.id.rawValue,
                    type: "playlist",
                    title: playlist.name,
                    artistName: playlist.curatorName,
                    url: playlist.url,
                    artworkURL: playlist.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .musicVideo(let video):
            return [
                MusicCatalogResult(
                    id: video.id.rawValue,
                    type: "musicVideo",
                    title: video.title,
                    artistName: video.artistName,
                    url: video.url,
                    artworkURL: video.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .station(let station):
            return [
                MusicCatalogResult(
                    id: station.id.rawValue,
                    type: "station",
                    title: station.name,
                    artistName: nil,
                    url: station.url,
                    artworkURL: station.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .curator(let curator):
            return [
                MusicCatalogResult(
                    id: curator.id.rawValue,
                    type: "curator",
                    title: curator.name,
                    artistName: nil,
                    url: curator.url,
                    artworkURL: curator.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .radioShow(let show):
            return [
                MusicCatalogResult(
                    id: show.id.rawValue,
                    type: "radioShow",
                    title: show.name,
                    artistName: show.hostName,
                    url: show.url,
                    artworkURL: show.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        case .recordLabel(let label):
            return [
                MusicCatalogResult(
                    id: label.id.rawValue,
                    type: "recordLabel",
                    title: label.name,
                    artistName: nil,
                    url: label.url,
                    artworkURL: label.artwork?.url(width: artworkSize, height: artworkSize)
                )
            ]
        @unknown default:
            return []
        }
    }
}

// MARK: - Library playlists

private struct MusicPlaylist: Encodable {
    let id: String
    let name: String
    /// `user`, `smart`, `folder`, or `system` for playlists Music manages itself,
    /// such as the library.
    let kind: String
    let trackCount: Int
    /// The ID of the folder that contains the playlist, if any.
    let parentID: String?
}

struct MusicPlaylistTrack: Encodable {
    let id: String
    let name: String
    let artist: String
    let album: String
    let duration: Double?
}

struct MusicPlaylistTracks: Encodable {
    let id: String
    let name: String
    let total: Int
    let offset: Int
    /// The offset of the next page, or `nil` when this page reaches the end.
    let nextOffset: Int?
    let tracks: [MusicPlaylistTrack]

    private enum CodingKeys: String, CodingKey {
        case id, name, total, offset, nextOffset, tracks
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(total, forKey: .total)
        try container.encode(offset, forKey: .offset)
        if let nextOffset {
            try container.encode(nextOffset, forKey: .nextOffset)
        } else {
            try container.encodeNil(forKey: .nextOffset)
        }
        try container.encode(tracks, forKey: .tracks)
    }
}

extension MusicService {
    /// The script that lists the user's playlists.
    ///
    /// Each playlist is a list of its persistent ID, name, kind, track count,
    /// and the persistent ID of its folder, or an empty string.
    static let playlistsScript = """
        tell application "Music"
            set playlistInfo to {}
            repeat with aPlaylist in ((every library playlist) & (every user playlist))
                set playlistKind to "user"
                if (special kind of aPlaylist) is folder then
                    set playlistKind to "folder"
                else if (special kind of aPlaylist) is not none then
                    set playlistKind to "system"
                else if smart of aPlaylist then
                    set playlistKind to "smart"
                end if
                set folderID to ""
                try
                    set folderID to persistent ID of parent of aPlaylist
                end try
                set end of playlistInfo to {persistent ID of aPlaylist, name of aPlaylist, playlistKind, count of tracks of aPlaylist, folderID}
            end repeat
            return playlistInfo
        end tell
        """

    /// Parses the `id` argument of `music_playlist_tracks`.
    ///
    /// Music's persistent IDs are 16 hexadecimal digits.
    /// Accepting only those keeps the ID safe to put in a script.
    ///
    /// - Returns: The ID in uppercase, as Music reports it.
    /// - Throws: An error when the value isn't a persistent ID.
    static func playlistID(from value: Value?) throws -> String {
        guard let id = value?.stringValue?.uppercased(),
            id.count == 16,
            id.allSatisfy(\.isHexDigit)
        else {
            throw NSError(
                domain: "MusicServiceError",
                code: 14,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Playlist ID must be a 16-digit hexadecimal ID from music_playlists_list"
                ]
            )
        }
        return id
    }

    /// Parses the `offset` and `limit` arguments of `music_playlist_tracks`.
    static func playlistTrackPage(from arguments: [String: Value]) throws -> (offset: Int, limit: Int) {
        var offset = 0
        if let value = arguments["offset"], !value.isNull {
            guard let parsed = exactInt(from: value), parsed >= 0 else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Offset must be a non-negative integer"]
                )
            }
            offset = parsed
        }

        var limit = defaultPlaylistTrackLimit
        if let value = arguments["limit"], !value.isNull {
            guard let parsed = exactInt(from: value),
                (1 ... maximumPlaylistTrackLimit).contains(parsed)
            else {
                throw NSError(
                    domain: "MusicServiceError",
                    code: 15,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Limit must be an integer between 1 and \(maximumPlaylistTrackLimit)"
                    ]
                )
            }
            limit = parsed
        }

        guard offset <= Int.max - limit else {
            throw NSError(
                domain: "MusicServiceError",
                code: 10,
                userInfo: [NSLocalizedDescriptionKey: "Offset is too large for the requested limit"]
            )
        }

        return (offset, limit)
    }

    /// The offset of the page after one that starts at `offset`,
    /// or `nil` when that page reaches the end of the playlist.
    static func nextPlaylistTrackOffset(offset: Int, limit: Int, total: Int) -> Int? {
        let next = offset + limit
        return next < total ? next : nil
    }

    /// The script that reads one page of a playlist's tracks.
    ///
    /// It returns an empty list when no playlist has the ID.
    /// Otherwise it returns the playlist's name, its track count,
    /// and lists of the page's persistent IDs, names, artists, albums, and durations.
    /// Each property is read for the whole page in one Apple event.
    ///
    /// - Parameter id: A persistent ID checked by ``playlistID(from:)``.
    static func playlistTracksScript(id: String, offset: Int, limit: Int) -> String {
        """
        tell application "Music"
            set matchingPlaylists to (every playlist whose persistent ID is "\(id)")
            if (count of matchingPlaylists) is 0 then return {}
            set thePlaylist to item 1 of matchingPlaylists
            set trackCount to count of tracks of thePlaylist
            set firstIndex to \(offset + 1)
            if firstIndex > trackCount then return {name of thePlaylist, trackCount, {}, {}, {}, {}, {}}
            set lastIndex to \(offset + limit)
            if lastIndex > trackCount then set lastIndex to trackCount
            set trackIDs to (persistent ID of tracks firstIndex thru lastIndex of thePlaylist) as list
            set trackNames to (name of tracks firstIndex thru lastIndex of thePlaylist) as list
            set trackArtists to (artist of tracks firstIndex thru lastIndex of thePlaylist) as list
            set trackAlbums to (album of tracks firstIndex thru lastIndex of thePlaylist) as list
            set trackDurations to (duration of tracks firstIndex thru lastIndex of thePlaylist) as list
            return {name of thePlaylist, trackCount, trackIDs, trackNames, trackArtists, trackAlbums, trackDurations}
        end tell
        """
    }

    private func fetchPlaylists() async throws -> [MusicPlaylist] {
        let descriptor = try await executeAppleScript(Self.playlistsScript)
        return listItems(from: descriptor).compactMap { item in
            let fields = listItems(from: item)
            guard fields.count >= 5, let id = fields[0].stringValue else {
                return nil
            }
            let parentID = fields[4].stringValue ?? ""
            return MusicPlaylist(
                id: id,
                name: fields[1].stringValue ?? "",
                kind: fields[2].stringValue ?? "user",
                trackCount: Int(fields[3].int32Value),
                parentID: parentID.isEmpty ? nil : parentID
            )
        }
    }

    private func fetchPlaylistTracks(id: String, offset: Int, limit: Int) async throws
        -> MusicPlaylistTracks
    {
        let script = Self.playlistTracksScript(id: id, offset: offset, limit: limit)
        let fields = listItems(from: try await executeAppleScript(script))
        guard !fields.isEmpty else {
            throw NSError(
                domain: "MusicServiceError",
                code: 16,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "No playlist has ID \(id). Use music_playlists_list to find playlist IDs."
                ]
            )
        }
        guard fields.count >= 7 else {
            throw NSError(
                domain: "MusicServiceError",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected Music app response"]
            )
        }

        let ids = listItems(from: fields[2])
        let names = listItems(from: fields[3])
        let artists = listItems(from: fields[4])
        let albums = listItems(from: fields[5])
        let durations = listItems(from: fields[6])

        var tracks: [MusicPlaylistTrack] = []
        for index in ids.indices {
            guard let trackID = ids[index].stringValue else { continue }
            let duration = index < durations.count ? durations[index].doubleValue : 0
            tracks.append(
                MusicPlaylistTrack(
                    id: trackID,
                    name: index < names.count ? names[index].stringValue ?? "" : "",
                    artist: index < artists.count ? artists[index].stringValue ?? "" : "",
                    album: index < albums.count ? albums[index].stringValue ?? "" : "",
                    duration: duration > 0 ? duration : nil
                )
            )
        }

        let total = Int(fields[1].int32Value)
        return MusicPlaylistTracks(
            id: id,
            name: fields[0].stringValue ?? "",
            total: total,
            offset: offset,
            nextOffset: Self.nextPlaylistTrackOffset(offset: offset, limit: limit, total: total),
            tracks: tracks
        )
    }
}

// MARK: - Library additions

/// The most items that `music_library_add` takes in one call.
private let maximumLibraryAddItems = 50

/// The longest catalog ID that `music_library_add` accepts.
private let maximumCatalogIDLength = 100

/// The result of adding one catalog item with `music_library_add`.
struct MusicLibraryAddResult: Encodable, Equatable, Sendable {
    enum Status: String, Encodable, Sendable {
        /// Apple Music accepted the request to add the item with a 2xx status, such as 202.
        case added
        /// The item was in the library before the call, so nothing changed.
        case alreadyInLibrary
        /// The item wasn't added, because Apple Music refused it or the request was never sent,
        /// such as when the catalog lookup that checks the item failed; `error` says why.
        case failed
        /// The outcome is unknown, such as after a timeout, a lost connection,
        /// a 5xx server error that can come after Apple Music accepted the item,
        /// or a 303 See Other that can point to the result of a completed request,
        /// so Apple Music may or may not have added it; `error` says what happened.
        /// Adding an item twice changes nothing, so sending it again is safe.
        case unconfirmed
        /// The call stopped before it sent this item,
        /// because the call was cancelled or "Allow tools that make changes" was turned off;
        /// `error` says which. Nothing was added, and sending the item again is safe.
        case notSent
    }

    /// The catalog ID that the client gave.
    let id: String
    /// The type that the client gave.
    let type: String
    var status: Status
    var title: String?
    var artistName: String?
    var error: String?
}

extension MusicService {
    /// A type of catalog item that the Apple Music API can add to the library,
    /// named as `music_catalog_search` names it.
    enum LibraryAddType: String, CaseIterable, Sendable {
        case song
        case album
        case playlist
        case musicVideo

        /// The resource type in Apple Music API paths and `ids[…]` parameters.
        var resourceType: String {
            switch self {
            case .song: return "songs"
            case .album: return "albums"
            case .playlist: return "playlists"
            case .musicVideo: return "music-videos"
            }
        }

        /// The type's name in messages.
        var noun: String {
            switch self {
            case .musicVideo: return "music video"
            default: return rawValue
            }
        }
    }

    /// A catalog item to add to the library.
    struct LibraryAddItem: Hashable, Sendable {
        let id: String
        let type: LibraryAddType
    }

    /// One entry of the `items` argument of `music_library_add`:
    /// an item to add, or the result for an entry that can't be added.
    enum LibraryAddRequest: Equatable, Sendable {
        case item(LibraryAddItem)
        case invalid(MusicLibraryAddResult)

        var item: LibraryAddItem? {
            if case .item(let item) = self { return item }
            return nil
        }
    }

    /// Parses the `items` argument of `music_library_add`.
    ///
    /// An entry with a missing or unknown ID or type becomes an `invalid` request,
    /// so that the call still adds the other entries and reports each one.
    /// Every entry stays in place, including one that repeats an earlier entry,
    /// so that the results match the entries one for one.
    ///
    /// - Throws: An error when the argument isn't an array of 1 to 50 entries.
    static func libraryAddRequests(from value: Value?) throws -> [LibraryAddRequest] {
        guard let entries = value?.arrayValue,
            (1 ... maximumLibraryAddItems).contains(entries.count)
        else {
            throw NSError(
                domain: "MusicServiceError",
                code: 19,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Items must be an array of 1 to \(maximumLibraryAddItems) objects, each with the id and type of a result from music_catalog_search. Nothing was added."
                ]
            )
        }

        return entries.map(libraryAddRequest(from:))
    }

    private static func libraryAddRequest(from entry: Value) -> LibraryAddRequest {
        let object = entry.objectValue
        let rawID = object?["id"]?.stringValue ?? ""
        let rawType = object?["type"]?.stringValue ?? ""

        func invalid(_ message: String) -> LibraryAddRequest {
            .invalid(
                MusicLibraryAddResult(
                    id: shortened(rawID),
                    type: shortened(rawType),
                    status: .failed,
                    error: message
                )
            )
        }

        guard isCatalogID(rawID) else {
            return invalid("The id must be a catalog ID from music_catalog_search. Nothing was added.")
        }
        guard let type = LibraryAddType(rawValue: rawType) else {
            let expected = LibraryAddType.allCases.map(\.rawValue).joined(separator: ", ")
            return invalid(
                "The type must be one of \(expected). Other catalog results, such as artists and stations, can't be added to the library. Nothing was added."
            )
        }
        return .item(LibraryAddItem(id: rawID, type: type))
    }

    /// The results of a call in which no entry can be added, or `nil` when one can.
    ///
    /// The tool returns these before it checks authorization and the account,
    /// so that the error for each entry isn't replaced by one error for the call.
    static func resultsWithoutValidItems(_ requests: [LibraryAddRequest]) -> [MusicLibraryAddResult]? {
        var results: [MusicLibraryAddResult] = []
        for request in requests {
            guard case .invalid(let result) = request else { return nil }
            results.append(result)
        }
        return results
    }

    /// A client's value, cut to the length of the longest catalog ID,
    /// so that a result doesn't repeat a long invalid value in full.
    static func shortened(_ value: String) -> String {
        guard value.count > maximumCatalogIDLength else { return value }
        return value.prefix(maximumCatalogIDLength) + "…"
    }

    /// Whether a string can be an Apple Music catalog ID,
    /// such as `1616728060` for an album or `pl.f4d106fed2bd41149aaacabb233eb5eb` for a playlist.
    ///
    /// Accepting only these characters keeps the ID safe to put in a URL.
    static func isCatalogID(_ id: String) -> Bool {
        guard (1 ... maximumCatalogIDLength).contains(id.count) else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-" || scalar == "_")
        }
    }

    /// The Apple Music API request that reads catalog items of one type
    /// with their relationship to the person's library.
    ///
    /// The response gives each item's title and artist,
    /// and a `library` relationship with data when the item is in the library.
    /// A catalog item that the storefront doesn't have is missing from the response.
    static func catalogLookupURL(storefront: String, type: LibraryAddType, ids: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.music.apple.com"
        components.path = "/v1/catalog/\(storefront)/\(type.resourceType)"
        components.queryItems = [
            URLQueryItem(name: "ids", value: ids.joined(separator: ",")),
            URLQueryItem(name: "relate", value: "library"),
        ]
        return components.url
    }

    /// The Apple Music API request that adds one catalog item to the library.
    ///
    /// The API answers 202 with no body,
    /// and it ignores an ID that it can't add instead of returning an error.
    static func libraryAddURL(for item: LibraryAddItem) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.music.apple.com"
        components.path = "/v1/me/library"
        components.queryItems = [
            URLQueryItem(name: "ids[\(item.type.resourceType)]", value: item.id)
        ]
        return components.url
    }

    /// What a catalog lookup says about one item.
    struct CatalogLookupEntry: Equatable, Sendable {
        var title: String?
        var artistName: String?
        var isInLibrary: Bool
    }

    private struct CatalogLookupResponse: Decodable {
        struct Resource: Decodable {
            struct Attributes: Decodable {
                var name: String?
                var artistName: String?
                var curatorName: String?
            }

            struct Relationships: Decodable {
                struct Relationship: Decodable {
                    struct Identifier: Decodable {
                        var id: String
                    }

                    var data: [Identifier]?
                }

                var library: Relationship?
            }

            var id: String
            var attributes: Attributes?
            var relationships: Relationships?
        }

        var data: [Resource]
    }

    /// Reads a response to a request from ``catalogLookupURL(storefront:type:ids:)``.
    ///
    /// - Returns: The entries by catalog ID.
    static func catalogLookupEntries(from data: Data) throws -> [String: CatalogLookupEntry] {
        let response = try JSONDecoder().decode(CatalogLookupResponse.self, from: data)
        var entries: [String: CatalogLookupEntry] = [:]
        for resource in response.data {
            let attributes = resource.attributes
            entries[resource.id] = CatalogLookupEntry(
                title: attributes?.name,
                artistName: attributes?.artistName ?? attributes?.curatorName,
                isInLibrary: !(resource.relationships?.library?.data ?? []).isEmpty
            )
        }
        return entries
    }

    /// The error for an Apple Music account that can't add catalog items to its library,
    /// or `nil` when it can.
    ///
    /// Adding catalog items needs an Apple Music subscription
    /// and Sync Library, which keeps the library in iCloud.
    static func libraryAddAccountError(
        canPlayCatalogContent: Bool,
        hasCloudLibraryEnabled: Bool
    ) -> NSError? {
        if !canPlayCatalogContent {
            return NSError(
                domain: "MusicServiceError",
                code: 17,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Adding Apple Music catalog items to the library needs an Apple Music subscription, and this account doesn't have one. Nothing was added."
                ]
            )
        }
        if !hasCloudLibraryEnabled {
            return NSError(
                domain: "MusicServiceError",
                code: 18,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Adding Apple Music catalog items to the library needs Sync Library, which is off. Turn it on in Music > Settings > General. Nothing was added."
                ]
            )
        }
        return nil
    }

    /// The result of an add request that answered with an HTTP status,
    /// whether MusicKit returned the response or threw `MusicDataRequest.Error`.
    ///
    /// - A 2xx status, such as 202, is `added`.
    /// - A 4xx status, such as 403, is a refusal, so it's `failed`.
    /// - A 303 See Other status is `unconfirmed`,
    ///   because it can point to the result of a `POST` that the server completed.
    /// - Any other 3xx status is `failed`: a redirect asks the client to send the request elsewhere,
    ///   so the server didn't act on it,
    ///   and URLSession follows the redirects that it can before MusicKit sees the response.
    /// - A 5xx status, such as 500, 502, 503, or 504, is `unconfirmed`,
    ///   because Apple Music may have accepted the item before a gateway or server failed.
    ///   Any other status is `unconfirmed` for the same reason: it doesn't say what happened.
    ///
    /// The message gives the status and the API's title and detail, if any.
    static func libraryAddOutcome(
        httpStatus status: Int,
        title: String = "",
        detail: String = ""
    ) -> (MusicLibraryAddResult.Status, error: String?) {
        var answer = "HTTP \(status)"
        let reason = [title, detail].filter { !$0.isEmpty }.joined(separator: ": ")
        if !reason.isEmpty {
            answer += ": \(reason)"
        }

        switch status {
        case 200 ..< 300:
            return (.added, nil)
        case 400 ..< 500:
            return (.failed, "Apple Music refused to add the item (\(answer)). Nothing was added.")
        case 303:
            return (
                .unconfirmed,
                "Couldn't confirm that this item was added: Apple Music answered \(answer), which can point to the result of a completed request. It may or may not be in the library; calling again is safe."
            )
        case 300 ..< 400:
            return (
                .failed,
                "Apple Music answered with a redirect (\(answer)) instead of adding the item. Nothing was added."
            )
        default:
            return (
                .unconfirmed,
                "Couldn't confirm that this item was added: Apple Music answered \(answer). It may or may not be in the library; calling again is safe."
            )
        }
    }

    /// The `URLError` codes that mean the request never reached Apple Music.
    private static let unsentURLErrorCodes: Set<URLError.Code> = [
        .badURL, .unsupportedURL, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        .notConnectedToInternet, .internationalRoamingOff, .callIsActive, .dataNotAllowed,
        .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
        .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
    ]

    /// The result of an add request that threw `error`.
    ///
    /// An error with an HTTP status follows ``libraryAddOutcome(httpStatus:title:detail:)``.
    /// An error that shows that the request was never sent is `failed`.
    /// A token error is `failed` too, on the inference that MusicKit gets its tokens
    /// before it sends a request; MusicKit's interface doesn't say so.
    /// Any other error, such as a timeout or a lost connection,
    /// can come after Apple Music received the request, so it's `unconfirmed`.
    static func libraryAddOutcome(error: any Error) -> (MusicLibraryAddResult.Status, error: String) {
        if let error = error as? MusicDataRequest.Error {
            let (status, message) = libraryAddOutcome(
                httpStatus: error.status,
                title: error.title,
                detail: error.detailText
            )
            // A thrown error is never a 2xx status; treat one as unknown rather than as an add.
            guard status != .added, let message else {
                return (.unconfirmed, "Couldn't confirm that this item was added: \(error.description)")
            }
            return (status, message)
        }
        if let error = error as? URLError, unsentURLErrorCodes.contains(error.code) {
            return (.failed, "The request wasn't sent: \(error.localizedDescription) Nothing was added.")
        }
        if error is MusicTokenRequestError {
            return (.failed, "The request wasn't sent: \(error.localizedDescription) Nothing was added.")
        }
        let nsError = error as NSError
        if nsError.domain == "MusicServiceError" {
            return (.failed, "\(error.localizedDescription) Nothing was added.")
        }
        return (
            .unconfirmed,
            "Couldn't confirm that this item was added: \(error.localizedDescription) It may or may not be in the library; calling again is safe."
        )
    }

    /// Throws when the Apple Music account can't add catalog items to its library.
    private func requireLibraryAddAccount() async throws {
        let subscription = try await MusicSubscription.current
        if let error = Self.libraryAddAccountError(
            canPlayCatalogContent: subscription.canPlayCatalogContent,
            hasCloudLibraryEnabled: subscription.hasCloudLibraryEnabled
        ) {
            throw error
        }
    }

    /// The steps of `music_library_add` that reach Apple Music or the settings,
    /// so that tests can run a whole batch without MusicKit.
    struct LibraryAddClient: Sendable {
        /// Reads each type's items from the catalog with their relationship to the library.
        /// The result has the entries or the error for each type of the items.
        var lookUp: @Sendable ([LibraryAddItem]) async -> [LibraryAddType: CatalogLookup]
        /// Sends the request that adds one item, and returns the response's HTTP status.
        var add: @Sendable (LibraryAddItem) async throws -> Int
        /// Whether Music's "Allow tools that make changes" setting is on.
        var areWritesEnabled: @Sendable () -> Bool
        /// The queue that runs calls one at a time.
        var queue: LibraryAddQueue
    }

    /// The queue for the calls of `music_library_add` that use MusicKit.
    private static let libraryAddQueue = LibraryAddQueue()

    /// The result of the catalog lookup for one type: the entries by catalog ID, or the error.
    typealias CatalogLookup = Result<[String: CatalogLookupEntry], any Error>

    /// The client that uses MusicKit and the person's settings.
    private var libraryAddClient: LibraryAddClient {
        LibraryAddClient(
            lookUp: { items in await Self.lookUpCatalogItems(items) },
            add: { item in try await Self.sendLibraryAdd(item) },
            areWritesEnabled: { self.areWritesEnabled() },
            queue: Self.libraryAddQueue
        )
    }

    /// Reads each type's items from the catalog with their relationship to the library.
    ///
    /// A type whose request fails has the request's error,
    /// and ``addToLibrary(_:using:)`` doesn't send its items,
    /// because only the lookup can show that an ID exists.
    /// When the storefront can't be read, every type has that error.
    private static func lookUpCatalogItems(
        _ items: [LibraryAddItem]
    ) async -> [LibraryAddType: CatalogLookup] {
        var idsByType: [LibraryAddType: [String]] = [:]
        for item in items where idsByType[item.type]?.contains(item.id) != true {
            idsByType[item.type, default: []].append(item.id)
        }

        let storefront: String
        do {
            storefront = try await MusicDataRequest.currentCountryCode
        } catch {
            log.error("Couldn't read the Apple Music storefront: \(error.localizedDescription)")
            return idsByType.mapValues { _ in .failure(error) }
        }

        var lookups: [LibraryAddType: CatalogLookup] = [:]
        for (type, ids) in idsByType {
            do {
                guard let url = catalogLookupURL(storefront: storefront, type: type, ids: ids) else {
                    throw NSError(
                        domain: "MusicServiceError",
                        code: 19,
                        userInfo: [NSLocalizedDescriptionKey: "The catalog IDs can't be put in a request."]
                    )
                }
                let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                lookups[type] = .success(try catalogLookupEntries(from: response.data))
            } catch {
                log.error("Couldn't look up catalog \(type.resourceType): \(error.localizedDescription)")
                lookups[type] = .failure(error)
            }
        }
        return lookups
    }

    /// Sends the request that adds one item to the library.
    ///
    /// - Returns: The HTTP status of the response.
    private static func sendLibraryAdd(_ item: LibraryAddItem) async throws -> Int {
        guard let url = libraryAddURL(for: item) else {
            throw NSError(
                domain: "MusicServiceError",
                code: 19,
                userInfo: [NSLocalizedDescriptionKey: "The catalog ID can't be put in a request."]
            )
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        let response = try await MusicDataRequest(urlRequest: urlRequest).response()
        return response.urlResponse.statusCode
    }

    /// Adds catalog items to the library, one request for each,
    /// so that one failure doesn't stop or hide the others.
    ///
    /// Items already in the library are skipped.
    /// An item whose catalog lookup failed isn't sent, and its result is `failed`:
    /// the add endpoint answers 202 even for an ID that it ignores,
    /// so only the lookup can show that the item exists and can be added.
    /// Right before each add request, the call stops if it was cancelled
    /// or if "Allow tools that make changes" was turned off,
    /// and the items it hasn't sent are reported as `notSent`.
    /// The results are in the order of `requests`, one for each.
    /// An item that repeats an earlier one is sent at most once,
    /// and its result is the earlier one's.
    ///
    /// Calls run one at a time, in the order they arrive,
    /// so that a call looks up its items only after the call before it has sent its adds.
    /// Without this, two calls with the same item could both find it missing
    /// and both send it.
    /// A call that is cancelled while it waits leaves the queue at once
    /// and reports its items as `notSent`.
    /// A call that waits while "Allow tools that make changes" is turned off
    /// stops at its first add, as a running call does.
    static func addToLibrary(
        _ requests: [LibraryAddRequest],
        using client: LibraryAddClient
    ) async -> [MusicLibraryAddResult] {
        do {
            return try await client.queue.run { await addToLibraryInTurn(requests, using: client) }
        } catch {
            return requests.map { request in
                switch request {
                case .invalid(let result):
                    return result
                case .item(let item):
                    return MusicLibraryAddResult(
                        id: item.id,
                        type: item.type.rawValue,
                        status: .notSent,
                        error:
                            "Not sent, because the call was cancelled while it waited for another call to add items. Nothing was added."
                    )
                }
            }
        }
    }

    /// Adds catalog items once the call's turn in the queue comes, for ``addToLibrary(_:using:)``.
    private static func addToLibraryInTurn(
        _ requests: [LibraryAddRequest],
        using client: LibraryAddClient
    ) async -> [MusicLibraryAddResult] {
        let lookups = await client.lookUp(requests.compactMap(\.item))

        var results: [MusicLibraryAddResult] = []
        var stopReason: String?
        var earlierResults: [LibraryAddItem: MusicLibraryAddResult] = [:]
        for request in requests {
            guard let item = request.item else {
                if case .invalid(let result) = request { results.append(result) }
                continue
            }
            if let earlier = earlierResults[item] {
                results.append(earlier)
                continue
            }
            let result = await addToLibrary(item, lookups: lookups, stopReason: &stopReason, using: client)
            earlierResults[item] = result
            results.append(result)
        }
        return results
    }

    /// Adds one item, or reports why it wasn't sent, for ``addToLibrary(_:using:)``.
    private static func addToLibrary(
        _ item: LibraryAddItem,
        lookups: [LibraryAddType: CatalogLookup],
        stopReason: inout String?,
        using client: LibraryAddClient
    ) async -> MusicLibraryAddResult {
        var result = MusicLibraryAddResult(id: item.id, type: item.type.rawValue, status: .failed)
        switch lookups[item.type] {
        case .success(let entries):
            guard let entry = entries[item.id] else {
                result.error =
                    "No \(item.type.noun) has this ID in the Apple Music catalog for this account's country or region. Nothing was added."
                return result
            }
            result.title = entry.title
            result.artistName = entry.artistName
            if entry.isInLibrary {
                result.status = .alreadyInLibrary
                return result
            }
        case .failure(let error):
            if let stopReason = checkForStop(&stopReason, using: client) {
                result.status = .notSent
                result.error = stopReason
            } else {
                result.error =
                    "Not sent, because the Apple Music catalog lookup failed, so the item couldn't be checked: \(error.localizedDescription) Nothing was added; calling again is safe."
            }
            return result
        case nil:
            result.error =
                "Not sent, because the Apple Music catalog lookup returned nothing for this item. Nothing was added."
            return result
        }

        if let stopReason = checkForStop(&stopReason, using: client) {
            result.status = .notSent
            result.error = stopReason
            return result
        }

        do {
            let status = try await client.add(item)
            (result.status, result.error) = libraryAddOutcome(httpStatus: status)
            log.debug("Adding catalog \(item.type.resourceType) \(item.id) answered HTTP \(status)")
        } catch {
            (result.status, result.error) = libraryAddOutcome(error: error)
        }
        return result
    }

    /// Records why the call stops, if it was cancelled
    /// or "Allow tools that make changes" was turned off,
    /// and returns the reason for every item after that.
    private static func checkForStop(_ stopReason: inout String?, using client: LibraryAddClient) -> String? {
        if stopReason == nil {
            do {
                try Task.checkCancellation()
                if !client.areWritesEnabled() {
                    stopReason =
                        "Not sent, because \"Allow tools that make changes\" was turned off for Music during the call. Nothing was added."
                }
            } catch {
                stopReason = "Not sent, because the call was cancelled before this item. Nothing was added."
            }
        }
        return stopReason
    }
}

/// Runs operations one at a time, in the order they arrive.
///
/// `music_library_add` uses it so that two calls don't look up and add the same item at the same time.
/// A waiting operation can't wait longer than the operations ahead of it,
/// and it leaves the queue at once when its task is cancelled.
actor LibraryAddQueue {
    private var isRunning = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    /// The number of operations that wait for their turn.
    var waitingCount: Int { waiters.count }

    /// Runs `operation` after the operations that came before it.
    ///
    /// A task that is cancelled while it waits usually leaves the queue at once.
    /// The cancellation handler removes the waiter in a separate task, though,
    /// so the turn can reach the waiter first.
    /// The task then checks for cancellation before `operation` starts,
    /// and gives the turn to the next waiter without running `operation`.
    ///
    /// - Throws: `CancellationError` when the task is cancelled before the operation starts.
    func run<T: Sendable>(_ operation: @Sendable () async -> T) async throws -> T {
        try await waitForTurn()
        defer { endTurn() }
        try Task.checkCancellation()
        return await operation()
    }

    private func waitForTurn() async throws {
        try Task.checkCancellation()
        guard isRunning else {
            isRunning = true
            return
        }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Gives the turn to the next waiting operation, if any.
    private func endTurn() {
        if waiters.isEmpty {
            isRunning = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    /// Removes a cancelled operation that still waits.
    /// An operation that already has its turn keeps it;
    /// `music_library_add` checks for cancellation before each add.
    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
