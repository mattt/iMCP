import Foundation
import MCP
import MusicKit
import iTunesLibrary
import os

// Reading the Music library through the iTunesLibrary framework, and the Apple Music API calls
// that put catalog songs in a playlist.
//
// Music's scripting interface has no catalog ID, explicit flag, or songs that are only in playlists.
// iTunesLibrary has all three, and lists the playlists in folders that scripting leaves out.
// Playlist and library membership are independent: a catalog song goes into a playlist through the
// API's playlist endpoint, which never adds it to the library, and only `music_library_add` adds to the library.

/// One read of the Music library.
struct MusicLibrarySnapshot: Sendable {
    struct Track: Sendable, Equatable {
        /// The kinds of item that the library holds. Only songs are in `music_library_tracks`.
        enum MediaKind: Sendable, Equatable {
            case song
            case musicVideo
            case other
        }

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
        let mediaKind: MediaKind
        var duration: Double? = nil
    }

    struct Playlist: Sendable, Equatable {
        let id: String
        let name: String
        /// `user`, `smart`, `folder`, or `system`.
        let kind: String
        let parentID: String?
        /// Track IDs in playlist order. A folder's are empty.
        let trackIDs: [String]
        var dateAdded: Date? = nil
        var globalID: String? = nil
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
}

/// Why a library read failed.
enum MusicLibraryError: LocalizedError, CustomStringConvertible, Equatable {
    case invalid(String)
    /// The user denied iMCP access to the Music library, or a policy restricts it.
    case denied
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message):
            return "Invalid argument: \(message)"
        case .denied:
            return
                "iMCP doesn't have access to the Music library. Allow iMCP in System Settings > Privacy & Security > Media & Apple Music."
        case .unreadable(let reason):
            return "iMCP can't read the Music library: \(reason)"
        }
    }

    /// The text that a client sees in the tool's error result.
    var description: String { errorDescription! }

    /// The error for a library that failed to load, given the app's Apple Music authorization.
    static func loadFailure(_ error: any Error, authorization: MusicAuthorization.Status) -> Self {
        switch authorization {
        case .denied, .restricted: .denied
        default: .unreadable(error.localizedDescription)
        }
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
            throw MusicLibraryError.loadFailure(error, authorization: MusicAuthorization.currentStatus)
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
            let mediaKind: MusicLibrarySnapshot.Track.MediaKind =
                switch item.mediaKind {
                case .kindSong: .song
                case .kindMusicVideo: .musicVideo
                default: .other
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
                mediaKind: mediaKind,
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

/// Playlists and folders being made, or made in the last few minutes.
///
/// Music can take over a minute to show what Apple Music made, longer than some connections last, and a client whose
/// answer was lost sees nothing new in the library and asks again. So an answer doesn't wait for Music for long, the
/// work goes on without its caller, and asking again returns the first one instead of making a second.
actor MusicCreations {
    struct Request: Hashable, Codable, Sendable {
        var kind: String
        var name: String
        var folderID: String?
    }

    static let shared = MusicCreations()
    static let lifetime: TimeInterval = 600
    static let toolNote =
        "If Music takes more than about 20 seconds to show it, the status is pending and it arrives by itself; the same call again returns it. Within 10 minutes, the same name in the same place returns the one already made (alreadyCreated) unless allowDuplicate is true."

    private struct Entry {
        var started: Date
        var work: Task<Value, any Error>
        var id: String?
    }

    /// A creation as it is kept across a restart, without its work.
    private struct Record: Codable {
        var request: Request
        var started: Date
        var id: String?
    }

    private static let defaultsKey = "musicRecentCreations"

    private let patience: Duration
    private let defaults: UserDefaults
    private let find: @Sendable (Request, Date) async throws -> String?
    private var entries: [Request: Entry] = [:]

    init(
        patience: Duration = .seconds(20),
        defaults: UserDefaults = .standard,
        find: @escaping @Sendable (Request, Date) async throws -> String? = {
            try await MusicCreations.findInLibrary($0, since: $1)
        }
    ) {
        self.patience = patience
        self.defaults = defaults
        self.find = find
    }

    /// The newest playlist or folder with the request's name and place that Music got since `started`.
    private static func findInLibrary(_ request: Request, since started: Date) async throws -> String? {
        try await MusicLibraryIndex.read().playlists
            .filter {
                $0.kind == (request.kind == "folder" ? "folder" : "user") && $0.name == request.name
                    && $0.parentID == request.folderID
                    && $0.dateAdded.map { $0 >= started.addingTimeInterval(-5) } ?? false
            }
            .max { ($0.dateAdded ?? .distantPast) < ($1.dateAdded ?? .distantPast) }?.id
    }

    private func records(now: Date) -> [Record] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
            let records = try? JSONDecoder().decode([Record].self, from: data)
        else { return [] }
        return records.filter { now.timeIntervalSince($0.started) < Self.lifetime }
    }

    private func save(_ records: [Record]) {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.defaultsKey)
    }

    private static func note(_ request: Request) -> String {
        "This \(request.kind) was made by an earlier call with the same name and place, so no other was made."
    }

    private static func pending(_ request: Request) -> Value {
        [
            "name": .string(request.name), "kind": .string(request.kind), "status": "pending",
            "note": .string(
                "Music hasn't shown the new \(request.kind) yet. It will arrive by itself. Make the same call again in a minute for its ID; that won't make a second one."
            ),
        ]
    }

    func create(
        _ request: Request,
        again: Bool = false,
        now: Date = Date(),
        make: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        entries = entries.filter { now.timeIntervalSince($0.value.started) < Self.lifetime }
        let earlier = again ? nil : entries[request]
        // Made before iMCP restarted: the work is gone, but what it made may be there.
        if earlier == nil, !again, let record = records(now: now).first(where: { $0.request == request }) {
            if let id = try await find(request, record.started) {
                return [
                    "id": .string(id), "name": .string(request.name), "kind": .string(request.kind),
                    "parentID": request.folderID.map(Value.string) ?? .null, "alreadyCreated": true,
                    "note": .string(Self.note(request)),
                ] as Value
            }
            // Music takes up to a minute or two to show it. After that, it was never made or is gone.
            if record.id == nil, now.timeIntervalSince(record.started) < 120 { return Self.pending(request) }
        }
        let work: Task<Value, any Error>
        if let earlier {
            work = earlier.work
        } else {
            save(
                records(now: now).filter { $0.request != request }
                    + [Record(request: request, started: now, id: nil)]
            )
            work = Task.detached(priority: .userInitiated) { try await make() }
            entries[request] = Entry(started: now, work: work)
            Task { await self.settle(request, work) }
        }
        guard var object = try await Self.value(of: work, within: patience)?.objectValue else {
            return Self.pending(request)
        }
        if earlier != nil {
            object["alreadyCreated"] = true
            object["note"] = .string(
                [object["note"]?.stringValue, Self.note(request)].compactMap { $0 }.joined(separator: " ")
            )
        }
        return .object(object)
    }

    /// Keeps the new ID, or drops a creation that failed so that it can be tried again.
    private func settle(_ request: Request, _ work: Task<Value, any Error>) async {
        let result = await work.result
        guard entries[request]?.work == work else { return }
        switch result {
        case .success(let value):
            let id = value.objectValue?["id"]?.stringValue
            entries[request]?.id = id
            var records = records(now: Date())
            for index in records.indices where records[index].request == request { records[index].id = id }
            save(records)
        case .failure:
            entries[request] = nil
            save(records(now: Date()).filter { $0.request != request })
        }
    }

    /// The work's value, or nil when it takes longer than `limit`. The work goes on either way.
    private static func value(of work: Task<Value, any Error>, within limit: Duration) async throws -> Value? {
        let (stream, continuation) = AsyncThrowingStream<Value?, any Error>.makeStream()
        let waiter = Task {
            do { continuation.yield(try await work.value) } catch { continuation.finish(throwing: error) }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            continuation.yield(nil)
        }
        defer {
            waiter.cancel()
            timer.cancel()
        }
        for try await value in stream { return value }
        throw CancellationError()
    }
}

/// Telling the playlist or folder that Apple Music just made from others with the same name.
///
/// Apple Music gives its own ID for what it made, and Music shows it later under another, so the two are matched by
/// name and place. Creations with the same name run one at a time, so that two of them never wait for each other's.
actor MusicNewItems {
    private struct Key: Hashable {
        var kind: String
        var name: String
    }

    static let shared = MusicNewItems()
    /// How long one that Music never showed can still turn up and be taken for a later one.
    static let lifetime: TimeInterval = 600

    private var running: Set<Key> = []
    private var waiting: [Key: [CheckedContinuation<Void, Never>]] = [:]
    private var unseen: [Key: [(folderID: String?, at: Date)]] = [:]

    /// Runs `work` once no other creation of this kind and name is running.
    func oneAtATime(kind: String, name: String, _ work: @Sendable () async throws -> Value) async throws -> Value {
        let key = Key(kind: kind, name: name)
        if !running.insert(key).inserted {
            await withCheckedContinuation { waiting[key, default: []].append($0) }
        }
        defer {
            if var next = waiting[key], !next.isEmpty {
                next.removeFirst().resume()
                waiting[key] = next.isEmpty ? nil : next
            } else {
                running.remove(key)
            }
        }
        return try await work()
    }

    /// Notes a creation that Music hadn't shown when its call gave up.
    func gaveUp(kind: String, name: String, folderID: String?, at date: Date = Date()) {
        unseen[Key(kind: kind, name: name), default: []].append((folderID, date))
    }

    /// The folders of the creations with this name that Music may still show; nil is the top level.
    func unseenFolders(kind: String, name: String, now: Date = Date()) -> [String?] {
        let key = Key(kind: kind, name: name)
        unseen[key]?.removeAll { now.timeIntervalSince($0.at) > Self.lifetime }
        return unseen[key]?.map(\.folderID) ?? []
    }

    /// The ID of the new playlist or folder, or nil while Music doesn't show one that can only be it.
    ///
    /// It is the one new item of its name in the right folder. Music can show an item at the top level before it puts
    /// it in its folder, so that one counts too, unless an earlier creation may be the one that turned up.
    static func find(
        kind: String,
        name: String,
        folderID: String?,
        before: Set<String>,
        unseenFolders: [String?],
        in playlists: [MusicLibrarySnapshot.Playlist]
    ) -> String? {
        let new = playlists.filter { !before.contains($0.id) && $0.kind == kind && $0.name == name }
        let inPlace = new.filter { $0.parentID == folderID }
        if !inPlace.isEmpty {
            let mayBeEarlier = folderID == nil ? !unseenFolders.isEmpty : unseenFolders.contains(folderID)
            return inPlace.count == 1 && !mayBeEarlier ? inPlace[0].id : nil
        }
        let atTop = new.filter { $0.parentID == nil }
        return atTop.count == 1 && unseenFolders.isEmpty ? atTop[0].id : nil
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

    /// Why Apple Music's web service won't add catalog songs to a playlist, and the way that works.
    static func notEditableMessage(_ name: String) -> String {
        "Apple Music's web service doesn't add catalog songs to \"\(name)\", because it's shared or someone else made it. Music itself can change a shared playlist: add the songs to a new playlist by catalogIDs, then add them to this one by the trackIDs they have there, a few at a time."
    }

    /// When each playlist was last looked up, and whether it is shared.
    private static let shared = OSAllocatedUnfairLock<[String: (at: ContinuousClock.Instant, shared: Bool)]>(
        initialState: [:]
    )

    /// Whether other people can have a say in a playlist, which Apple Music reports as one its API can't edit.
    /// Music matches each edit of such a playlist to the copy it last got from Apple, so it needs more care.
    /// False when Apple Music can't be asked.
    static func isShared(_ id: String) async -> Bool {
        if let known = shared.withLock({ $0[id] }), known.at.duration(to: .now) < .seconds(300) { return known.shared }
        guard let playlist = try? await MusicLibraryIndex.read().playlist(id),
            let candidates = try? await allPlaylists(), let found = match(playlist, in: candidates)
        else { return false }
        shared.withLock { $0[id] = (.now, !found.canEdit) }
        return !found.canEdit
    }

    /// The cloud ID of a library playlist. A playlist made a moment ago reaches Apple Music after some
    /// seconds, so this keeps looking for up to `wait`.
    static func playlistID(for playlist: MusicLibrarySnapshot.Playlist, wait: Duration = .seconds(45)) async throws
        -> String
    {
        let found = try await cloudPlaylist(for: playlist, wait: wait)
        guard found.canEdit else { throw MusicPlaylistWriteError.notEditable(notEditableMessage(playlist.name)) }
        return found.id
    }

    /// The cloud copy of a library playlist, also one that Apple Music marks as not editable.
    static func cloudPlaylist(
        for playlist: MusicLibrarySnapshot.Playlist,
        wait: Duration = .seconds(45)
    ) async throws -> (id: String, canEdit: Bool) {
        if let id = await IDs.shared.id(for: playlist.id) { return (id, true) }
        let deadline = ContinuousClock.now + wait
        while true {
            let candidates = try await allPlaylists()
            if let found = match(playlist, in: candidates) {
                if found.canEdit { await IDs.shared.set(found.id, for: playlist.id) }
                return (found.id, found.canEdit)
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
    ///
    /// The songs go in several requests. `willSend` gets each request's songs just before it, and stops there by throwing.
    static func appendToPlaylist(
        _ catalogIDs: [String],
        cloudPlaylistID: String,
        willSend: ([String]) throws -> Void
    ) async throws {
        try await inRequests(catalogIDs, willSend: willSend) { chunk in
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

    static func inRequests(
        _ catalogIDs: [String],
        willSend: ([String]) throws -> Void,
        send: ([String]) async throws -> Void
    ) async throws {
        for start in stride(from: 0, to: catalogIDs.count, by: 25) {
            let chunk = Array(catalogIDs[start ..< min(start + 25, catalogIDs.count)])
            try willSend(chunk)
            try await send(chunk)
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
