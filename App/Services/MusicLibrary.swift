import Foundation
import MCP
import MusicKit
import iTunesLibrary

// Reading the Music library through the iTunesLibrary framework, and the Apple Music API calls
// that put catalog songs in a playlist or the library.
//
// Music's scripting interface has no catalog ID, explicit flag, or songs that are only in playlists.
// iTunesLibrary has all three, and lists the playlists in folders that scripting leaves out.
// Playlist and library membership are independent: a catalog song goes into a playlist through the
// API's playlist endpoint, which never adds it to the library, and only `music_library_add` adds to the library.

/// One read of the Music library.
struct MusicLibrarySnapshot: Sendable {
    struct Track: Sendable, Equatable {
        let id: String
        let name: String
        let artist: String
        let album: String
        let genre: String
        let dateAdded: Date?
        /// The Apple Music catalog (store) ID, when the track has one.
        let catalogID: String?
        /// `explicit`, `clean`, or nil.
        let contentRating: String?
        /// False for a song that is only in playlists.
        let inLibrary: Bool
        let duration: Double?
    }

    struct Playlist: Sendable, Equatable {
        let id: String
        let name: String
        /// `user`, `smart`, `folder`, or `system`.
        let kind: String
        let parentID: String?
        /// Track IDs in playlist order. A folder's are empty.
        let trackIDs: [String]
        let dateAdded: Date?
        let globalID: String?
    }

    let tracks: [String: Track]
    let playlists: [Playlist]

    func playlist(_ id: String) -> Playlist? { playlists.first { $0.id == id } }

    /// The playlists the user filled that hold each track. Smart playlists are left out: they follow
    /// the library by their rules, and lag behind a change.
    var memberships: [String: [Playlist]] {
        var result: [String: [Playlist]] = [:]
        for playlist in playlists where playlist.kind == "user" {
            for id in Set(playlist.trackIDs) { result[id, default: []].append(playlist) }
        }
        return result
    }

    /// The tracks with a catalog ID, by that ID.
    var tracksByCatalogID: [String: [Track]] {
        var result: [String: [Track]] = [:]
        for track in tracks.values {
            if let catalogID = track.catalogID { result[catalogID, default: []].append(track) }
        }
        return result
    }

    /// Whether a library track has exactly this catalog ID.
    func isInLibrary(catalogID: String) -> Bool {
        tracks.values.contains { $0.catalogID == catalogID && $0.inLibrary }
    }
}

enum MusicLibraryIndex {
    static func hex(_ number: NSNumber) -> String { String(format: "%016llX", number.uint64Value) }

    /// The value of a property that iTunesLibrary has but doesn't document, or nil where this macOS lacks it.
    private static func value(_ object: NSObject, _ key: String) -> Any? {
        object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
    }

    /// Reads the whole library. It takes about a second for ten thousand tracks.
    static func load() throws -> MusicLibrarySnapshot {
        let library: ITLibrary
        do {
            library = try ITLibrary(apiVersion: "1.1", options: .lazyLoadData)
        } catch {
            throw MusicPlaylistWriteError.scriptFailed(
                "iMCP can't read the Music library (\(error.localizedDescription)). Allow iMCP in System Settings > Privacy & Security > Media & Apple Music."
            )
        }
        var tracks: [String: MusicLibrarySnapshot.Track] = [:]
        for item in library.allMediaItems {
            let id = hex(item.persistentID)
            let storeID = (value(item, "storeItemID") as? NSNumber)?.int64Value ?? 0
            let adamID = (value(item, "subscriptionAdamID") as? NSNumber)?.int64Value ?? 0
            let catalogID = storeID > 0 ? String(storeID) : adamID > 0 ? String(adamID) : nil
            let rating: String? =
                switch item.lyricsContentRating {
                case .explicit: "explicit"
                case .clean: "clean"
                default: nil
                }
            tracks[id] = .init(
                id: id,
                name: item.title,
                artist: item.artist?.name ?? "",
                album: item.album.title ?? "",
                genre: item.genre,
                dateAdded: item.addedDate,
                catalogID: catalogID,
                contentRating: rating,
                inLibrary: (value(item, "isPlaylistOnly") as? Bool) != true,
                duration: item.totalTime > 0 ? Double(item.totalTime) / 1000 : nil
            )
        }
        let playlists = library.allPlaylists.map { playlist in
            let kind: String
            if playlist.kind == .folder {
                kind = "folder"
            } else if playlist.isPrimary || playlist.distinguishedKind != .kindNone {
                kind = "system"
            } else if playlist.kind == .smart || playlist.kind == .genius || playlist.kind == .geniusMix {
                kind = "smart"
            } else {
                kind = "user"
            }
            return MusicLibrarySnapshot.Playlist(
                id: hex(playlist.persistentID),
                name: playlist.name,
                kind: kind,
                parentID: playlist.parentID.map(hex),
                trackIDs: kind == "folder" ? [] : playlist.items.map { hex($0.persistentID) },
                dateAdded: value(playlist, "addedDate") as? Date,
                globalID: value(playlist, "globalID") as? String
            )
        }
        return .init(tracks: tracks, playlists: playlists)
    }

    /// Reads the library off the calling task's thread.
    static func read() async throws -> MusicLibrarySnapshot {
        try await Task.detached(priority: .userInitiated) { try load() }.value
    }
}

/// When iMCP last had Music change the cloud library.
///
/// Music keeps one connection to iCloud for its changes. After a minute or two without use it can be dead, and
/// Music then loses the first change it sends and doesn't send it again: a deleted playlist stays in iCloud and
/// comes back, and a new folder exists only on this Mac.
actor MusicCloudEdits {
    static let shared = MusicCloudEdits()
    /// Connections were still good after 73 idle seconds and lost after 130.
    static let idleLimit: Duration = .seconds(45)
    private var last: ContinuousClock.Instant?

    func mayHaveLostConnection(now: ContinuousClock.Instant = .now) -> Bool {
        guard let last else { return true }
        return last.duration(to: now) > Self.idleLimit
    }

    func edited(at time: ContinuousClock.Instant = .now) { last = time }
}

/// The Apple Music API calls on the user's cloud library.
enum MusicCloudLibrary {
    /// Library playlist IDs (`p.…`) by persistent ID, for this run of the app.
    actor IDs {
        static let shared = IDs()
        private var ids: [String: String] = [:]
        func id(for persistentID: String) -> String? { ids[persistentID] }
        func set(_ id: String, for persistentID: String) { ids[persistentID] = id }
    }

    struct CloudPlaylist: Equatable {
        let id: String
        let name: String
        let dateAdded: Date?
        let canEdit: Bool
        let globalID: String?
    }

    struct CloudFolder: Equatable {
        let id: String
        let name: String
        let dateAdded: Date?
    }

    /// Picks the cloud playlist that is the local playlist: by its global ID, then by a name that only one
    /// has, then by the closest date added within ten minutes. Apple Music can list a shared copy that can't be
    /// edited beside the user's own, so one that can be edited comes first.
    static func match(_ playlist: MusicLibrarySnapshot.Playlist, in candidates: [CloudPlaylist]) -> CloudPlaylist? {
        if let globalID = playlist.globalID {
            let same = candidates.filter { $0.globalID == globalID }
            if let found = same.first(where: \.canEdit) ?? same.first { return found }
        }
        var named = candidates.filter { $0.name == playlist.name }
        if named.contains(where: \.canEdit) { named = named.filter(\.canEdit) }
        if named.count == 1 { return named[0] }
        guard let added = playlist.dateAdded else { return nil }
        return
            named
            .compactMap { candidate in
                candidate.dateAdded.map { (candidate, abs($0.timeIntervalSince(added))) }
            }
            .filter { $0.1 < 600 }
            .min { $0.1 < $1.1 }?.0
    }

    /// Picks the cloud folder that is the local folder: by a name that only one has, then by date added.
    /// `sharesName` says that another local folder has the same name, so the name alone settles nothing.
    static func match(
        _ folder: MusicLibrarySnapshot.Playlist,
        in candidates: [CloudFolder],
        sharesName: Bool = false
    ) -> CloudFolder? {
        let named = candidates.filter { $0.name == folder.name }
        if named.count == 1, !sharesName { return named[0] }
        guard let added = folder.dateAdded else { return nil }
        return
            named
            .compactMap { candidate in
                candidate.dateAdded.map { (candidate, abs($0.timeIntervalSince(added))) }
            }
            .filter { $0.1 < 600 }
            .min { $0.1 < $1.1 }?.0
    }

    static func parsePlaylists(_ data: Data) -> (playlists: [CloudPlaylist], next: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], nil) }
        let formatter = ISO8601DateFormatter()
        let playlists = (object["data"] as? [[String: Any]] ?? []).compactMap { item -> CloudPlaylist? in
            guard let id = item["id"] as? String else { return nil }
            let attributes = item["attributes"] as? [String: Any] ?? [:]
            let playParams = attributes["playParams"] as? [String: Any] ?? [:]
            return CloudPlaylist(
                id: id,
                name: attributes["name"] as? String ?? "",
                dateAdded: (attributes["dateAdded"] as? String).flatMap { formatter.date(from: $0) },
                canEdit: attributes["canEdit"] as? Bool ?? false,
                globalID: playParams["globalId"] as? String
            )
        }
        return (playlists, object["next"] as? String)
    }

    private static func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "https://api.music.apple.com" + path) else {
            throw MusicPlaylistWriteError.scriptFailed("bad Apple Music request")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if method != "GET" {
            // A connection that sat idle can be dead without either end knowing, on a phone's hotspot for one.
            // The system sends a GET again on a new connection, but not a change, which is lost. So a GET goes first.
            let check = URLRequest(url: URL(string: "https://api.music.apple.com/v1/me/storefront")!)
            _ = try? await MusicDataRequest(urlRequest: check).response()
        }
        return try await MusicDataRequest(urlRequest: request).response().data
    }

    /// Every library playlist, the ones inside folders too: the playlists endpoint lists only the top level,
    /// so each folder's children are read as well.
    static func allPlaylists() async throws -> [CloudPlaylist] {
        var result: [CloudPlaylist] = []
        var seen = Set<String>()
        func readPages(from start: String) async throws -> [String] {
            var folders: [String] = []
            var path: String? = start
            while let next = path {
                let data = try await request(next)
                let page = parsePlaylists(data)
                for playlist in page.playlists where playlist.id.hasPrefix("p.") && seen.insert(playlist.id).inserted {
                    result.append(playlist)
                }
                folders += folderIDs(data)
                path = page.next
            }
            return folders
        }
        _ = try await readPages(from: "/v1/me/library/playlists?limit=100")
        var pending =
            (try? await readPages(from: "/v1/me/library/playlist-folders/p.playlistsroot/children?limit=100"))
            ?? []
        var visited = Set<String>()
        while let folder = pending.popLast() {
            guard visited.insert(folder).inserted else { continue }
            pending +=
                (try? await readPages(from: "/v1/me/library/playlist-folders/\(folder)/children?limit=100")) ?? []
        }
        return result
    }

    /// The folders in a page of library resources.
    static func parseFolders(_ data: Data) -> [CloudFolder] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let formatter = ISO8601DateFormatter()
        return (object["data"] as? [[String: Any]] ?? []).compactMap { item in
            guard (item["type"] as? String) == "library-playlist-folders", let id = item["id"] as? String else {
                return nil
            }
            let attributes = item["attributes"] as? [String: Any]
            return CloudFolder(
                id: id,
                name: attributes?["name"] as? String ?? "",
                dateAdded: (attributes?["dateAdded"] as? String).flatMap { formatter.date(from: $0) }
            )
        }
    }

    static func folderIDs(_ data: Data) -> [String] { parseFolders(data).map(\.id) }

    /// Every playlist folder, the ones inside folders too.
    static func allFolders() async throws -> [CloudFolder] {
        var result: [CloudFolder] = []
        var pending = ["p.playlistsroot"]
        var visited = Set<String>()
        while let folder = pending.popLast() {
            guard visited.insert(folder).inserted else { continue }
            var path: String? = "/v1/me/library/playlist-folders/\(folder)/children?limit=100"
            while let next = path {
                let data = try await request(next)
                let found = parseFolders(data)
                result += found
                pending += found.map(\.id)
                path = parsePlaylists(data).next
            }
        }
        return result
    }

    /// The cloud ID of a library folder, or nil when Apple Music doesn't list it.
    static func folderID(for folder: MusicLibrarySnapshot.Playlist, sharesName: Bool) async throws -> String? {
        if let id = await IDs.shared.id(for: folder.id) { return id }
        guard let found = match(folder, in: try await allFolders(), sharesName: sharesName) else { return nil }
        await IDs.shared.set(found.id, for: folder.id)
        return found.id
    }

    /// The body that creates a playlist or a folder, at the top level or in the cloud folder `parent`.
    static func creationBody(name: String, description: String = "", parent: String?) throws -> Data {
        var attributes: [String: Any] = ["name": name]
        if !description.isEmpty { attributes["description"] = description }
        var body: [String: Any] = ["attributes": attributes]
        if let parent {
            body["relationships"] = ["parent": ["data": [["id": parent, "type": "library-playlist-folders"]]]]
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// Creates a folder in the cloud library and returns its cloud ID. Music shows it some seconds later.
    static func createFolder(name: String, parent: String?) async throws -> String {
        let data = try await request(
            "/v1/me/library/playlist-folders",
            method: "POST",
            body: try creationBody(name: name, parent: parent)
        )
        guard let id = parseFolders(data).first?.id else {
            throw MusicPlaylistWriteError.failed("Apple Music didn't return the new folder's ID.")
        }
        return id
    }

    /// The cloud ID of a library playlist. A playlist made a moment ago reaches Apple Music after some
    /// seconds, so this keeps looking for up to `wait`.
    static func playlistID(for playlist: MusicLibrarySnapshot.Playlist, wait: Duration = .seconds(45)) async throws
        -> String
    {
        if let id = await IDs.shared.id(for: playlist.id) { return id }
        let deadline = ContinuousClock.now + wait
        while true {
            let candidates = try await allPlaylists()
            if let found = match(playlist, in: candidates) {
                guard found.canEdit else {
                    throw MusicPlaylistWriteError.notEditable(
                        "Apple Music doesn't let that playlist be changed. Only playlists that you made can take catalog songs."
                    )
                }
                await IDs.shared.set(found.id, for: playlist.id)
                return found.id
            }
            guard ContinuousClock.now < deadline else {
                let named = candidates.filter { $0.name == playlist.name }
                throw MusicPlaylistWriteError.failed(
                    "Apple Music doesn't list the playlist \"\(playlist.name)\" yet, so catalog songs can't be added to it. Check that Sync Library is on, then try again in a minute. (Apple Music lists \(candidates.count) playlists; \(named.count) with this name\(named.isEmpty ? "" : ": " + named.map { "\($0.id) added \($0.dateAdded.map { "\($0)" } ?? "?")" }.joined(separator: ", ")); local date added \(playlist.dateAdded.map { "\($0)" } ?? "?"), global ID \(playlist.globalID ?? "none").)"
                )
            }
            try await Task.sleep(for: .seconds(3))
        }
    }

    /// Creates an empty playlist in the cloud library and returns its cloud ID. Music shows it some seconds later.
    static func createPlaylist(name: String, description: String, parent: String?) async throws -> String {
        let data = try await request(
            "/v1/me/library/playlists",
            method: "POST",
            body: try creationBody(name: name, description: description, parent: parent)
        )
        guard let id = parsePlaylists(data).playlists.first?.id else {
            throw MusicPlaylistWriteError.failed("Apple Music didn't return the new playlist's ID.")
        }
        return id
    }

    /// The catalog IDs of the cloud copy of a library playlist's tracks, in order, leaving out tracks without one.
    static func trackCatalogIDs(cloudPlaylistID: String) async throws -> [String] {
        var ids: [String] = []
        var path: String? = "/v1/me/library/playlists/\(cloudPlaylistID)/tracks?limit=100"
        while let next = path {
            let data = try await request(next)
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            for item in object?["data"] as? [[String: Any]] ?? [] {
                let attributes = item["attributes"] as? [String: Any]
                let playParams = attributes?["playParams"] as? [String: Any]
                if let id = playParams?["catalogId"] as? String { ids.append(id) }
            }
            path = object?["next"] as? String
        }
        return ids
    }

    /// Appends catalog songs to a library playlist, in order. It doesn't add them to the library.
    static func appendToPlaylist(_ catalogIDs: [String], cloudPlaylistID: String) async throws {
        for start in stride(from: 0, to: catalogIDs.count, by: 25) {
            let chunk = catalogIDs[start ..< min(start + 25, catalogIDs.count)]
            let body = try JSONSerialization.data(withJSONObject: [
                "data": chunk.map { ["id": $0, "type": "songs"] }
            ])
            _ = try await request(
                "/v1/me/library/playlists/\(cloudPlaylistID)/tracks",
                method: "POST",
                body: body
            )
        }
    }

    /// Adds catalog songs to the library, a few requests at once. Returns the failures by catalog ID.
    static func addToLibrary(_ catalogIDs: [String]) async -> [String: String] {
        await withTaskGroup(of: ([String], String?).self) { group in
            for start in stride(from: 0, to: catalogIDs.count, by: 25) {
                let chunk = Array(catalogIDs[start ..< min(start + 25, catalogIDs.count)])
                group.addTask {
                    do {
                        _ = try await request(
                            "/v1/me/library?ids[songs]=\(chunk.joined(separator: ","))",
                            method: "POST"
                        )
                        return (chunk, nil)
                    } catch {
                        return (chunk, error.localizedDescription)
                    }
                }
            }
            var failures: [String: String] = [:]
            for await (chunk, failure) in group {
                if let failure { for id in chunk { failures[id] = failure } }
            }
            return failures
        }
    }

    /// The catalog's title, artist and album for each song ID that exists.
    static func catalogSongs(_ ids: [String]) async throws -> [String: MusicKit.Song] {
        var catalog: [String: MusicKit.Song] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            let chunk = ids[start ..< min(start + 100, ids.count)]
            let request = MusicCatalogResourceRequest<MusicKit.Song>(
                matching: \.id,
                memberOf: chunk.map { MusicItemID($0) }
            )
            for song in try await request.response().items { catalog[song.id.rawValue] = song }
        }
        return catalog
    }
}
