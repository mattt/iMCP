import Foundation
import MCP
import MusicKit

// The Music tools that create a playlist and add songs to one.
//
// Both send their changes to the Apple Music API,
// so a change is in the cloud library at once and Music then brings it to this Mac.
// They don't edit a playlist through Music's scripting interface,
// because Music can lose such an edit on its way to iCloud.

/// The most songs that `music_playlist_add_tracks` takes in one call.
private let maximumPlaylistAddSongs = 100

/// The most characters that a playlist's name or description can have.
private let maximumPlaylistTextLength = 255

/// A call that the playlist tools refuse, or a change that they didn't send.
enum MusicPlaylistError: LocalizedError, CustomStringConvertible, Equatable {
    case invalid(String)
    case refused(String)
    /// The call was cancelled, or its permission was turned off, before it sent the change.
    case notSent(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return "Invalid argument: \(message)"
        case .refused(let message): return message
        case .notSent(let reason): return "Not sent, because \(reason)."
        }
    }

    var description: String { errorDescription! }
}

/// The result of adding one song with `music_playlist_add_tracks`.
struct MusicPlaylistAddResult: Encodable, Equatable, Sendable {
    enum Status: String, Encodable, Sendable {
        /// Apple Music took the song, and Music shows it in the playlist.
        case added
        /// Apple Music took the song, in this call or an earlier one, but Music doesn't show it yet.
        case pending
        /// The song wasn't added; `error` says why.
        case failed
        /// The request, in this call or an earlier one, doesn't tell whether Apple Music added the song.
        case unconfirmed
        /// The song wasn't sent, so nothing was added; `error` says why.
        case notSent
    }

    /// The track ID that the client gave, if it gave one.
    var trackID: String?
    var catalogID: String?
    var title: String?
    var artistName: String?
    /// The ID of the track that Music shows in the playlist for this song.
    var playlistTrackID: String?
    var status = Status.failed
    var error: String?
    var note: String?

    var isAwaited: Bool { status == .pending || status == .unconfirmed }
}

/// The answer of `music_playlist_add_tracks`.
struct MusicPlaylistAddAnswer: Encodable {
    let id: String
    let name: String
    var trackCount: Int
    var songs: [MusicPlaylistAddResult]
}

extension MusicService {
    @ToolBuilder var musicPlaylistWriteTools: [Tool] {
        Tool(
            name: "music_playlist_create",
            description: """
                Create an empty playlist at the top level of the user's Music library. \
                It is made through Apple Music, so it is on the user's other devices too. \
                The status is created when Music shows the playlist, and the result has its ID. \
                It is pending when Music hasn't shown it after about 20 seconds; \
                make the same call again in a minute to get the ID. \
                For 10 minutes, and after that until a call has returned the ID, \
                a call with the same name returns the first playlist, with alreadyCreated, \
                or pending while Music doesn't show it, and never makes a second one. \
                If Apple Music didn't confirm the playlist, which the note says, this ends after 10 minutes, \
                and the result stays pending; look for the playlist with music_playlists_list. \
                Music allows several playlists with one name, so check music_playlists_list first. \
                Needs an Apple Music subscription with Sync Library on. \
                Allowed only while "Allow tools that make changes" is on in iMCP's Music settings.
                """,
            inputSchema: .object(
                properties: [
                    "name": .string(
                        description: "The playlist's name",
                        minLength: 1,
                        maxLength: maximumPlaylistTextLength
                    ),
                    "description": .string(
                        description: "The playlist's description",
                        maxLength: maximumPlaylistTextLength
                    ),
                ],
                required: ["name"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Create Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: true
            )
        ) { arguments in
            // `Service.call` refuses the call first; this keeps the tool safe where it is called directly.
            guard self.areWritesEnabled() else { throw WritesDisabledError(tool: "music_playlist_create") }
            guard let name = try Self.playlistText(arguments["name"], name: "name"), !name.isEmpty else {
                throw MusicPlaylistError.invalid("name is required")
            }
            let description = try Self.playlistText(arguments["description"], name: "description")
            try await self.authorizeCatalogAccess()
            try await self.requireLibraryAddAccount(for: "Changing playlists")
            return try await self.playlistClient.create(name: name, description: description)
        }

        Tool(
            name: "music_playlist_add_tracks",
            description: """
                Add songs to the end of a playlist that the user filled themselves, through Apple Music. \
                Give catalogIDs, from music_catalog_search results of type song, \
                trackIDs, from music_library_tracks or music_playlist_tracks, or both; trackIDs are added first. \
                A track is added by its Apple Music catalog ID, \
                so a song that only the library has, such as one from a CD, fails. \
                A song is added once in each call, also when its ID is given twice. \
                Returns one result for each ID, with status added, pending, failed, unconfirmed, or notSent. \
                added means Music shows the song in the playlist, and playlistTrackID is its track there. \
                pending means Apple Music took the song, but Music didn't show it within about 20 seconds. \
                failed and notSent mean the song wasn't added; error says why. \
                unconfirmed means the outcome is unknown, such as after a timeout, in this call or an earlier one. \
                Check music_playlist_tracks before adding a pending or unconfirmed song again. \
                For 10 minutes, or until iMCP quits, a song that Music doesn't show yet isn't sent to the same playlist again. \
                Songs stay out of the library, unless Music is set to add playlist songs to it. \
                Smart playlists, folders, shared playlists, and playlists that Music manages can't be changed. \
                Needs an Apple Music subscription with Sync Library on. \
                Allowed only while "Allow tools that make changes" is on in iMCP's Music settings.
                """,
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID, from music_playlists_list"),
                    "trackIDs": .array(
                        description: "The IDs of tracks that Music has",
                        items: .string(),
                        maxItems: maximumPlaylistAddSongs
                    ),
                    "catalogIDs": .array(
                        description:
                            "The IDs of Apple Music catalog songs. trackIDs and catalogIDs can have at most \(maximumPlaylistAddSongs) IDs together",
                        items: .string(),
                        maxItems: maximumPlaylistAddSongs
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Add Tracks to Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: true
            )
        ) { arguments in
            guard self.areWritesEnabled() else { throw WritesDisabledError(tool: "music_playlist_add_tracks") }
            let id = try Self.playlistID(from: arguments["id"])
            let (trackIDs, catalogIDs) = try Self.playlistAddIDs(from: arguments)
            try await self.authorizeCatalogAccess()
            try await self.requireLibraryAddAccount(for: "Changing playlists")
            return try await self.playlistClient.add(trackIDs: trackIDs, catalogIDs: catalogIDs, to: id)
        }
    }

    /// Reads the name or description of a new playlist, without the spaces around it.
    static func playlistText(_ value: Value?, name: String) throws -> String? {
        guard let value, !value.isNull else { return nil }
        guard let text = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw MusicPlaylistError.invalid("\(name) must be a string")
        }
        guard text.count <= maximumPlaylistTextLength else {
            throw MusicPlaylistError.invalid("\(name) can have at most \(maximumPlaylistTextLength) characters")
        }
        guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" }),
            name != "name" || !text.contains("\n")
        else { throw MusicPlaylistError.invalid("\(name) can't contain control characters") }
        return text
    }

    /// Reads the `trackIDs` and `catalogIDs` arguments of `music_playlist_add_tracks`.
    static func playlistAddIDs(from arguments: [String: Value]) throws -> (tracks: [String], catalog: [String]) {
        func ids(_ name: String, _ hint: String, _ isValid: (String) -> Bool) throws -> [String] {
            guard let value = arguments[name], !value.isNull else { return [] }
            guard let items = value.arrayValue else { throw MusicPlaylistError.invalid("\(name) must be an array") }
            return try items.map { item in
                guard let id = item.stringValue?.uppercased(), isValid(id) else {
                    throw MusicPlaylistError.invalid("each of \(name) must be \(hint)")
                }
                return id
            }
        }
        let tracks = try ids("trackIDs", "a 16-digit hexadecimal ID, as music_library_tracks gives it") {
            $0.count == 16 && $0.allSatisfy(\.isHexDigit)
        }
        let catalog = try ids(
            "catalogIDs",
            "a song's numeric ID, as music_catalog_search returns it for type song",
            MusicLibraryQuery.isCatalogID
        )
        guard (1 ... maximumPlaylistAddSongs).contains(tracks.count + catalog.count) else {
            throw MusicPlaylistError.invalid(
                "give 1 to \(maximumPlaylistAddSongs) IDs in trackIDs and catalogIDs together"
            )
        }
        return (tracks, catalog)
    }

    /// The client that uses MusicKit, the library on this Mac, and the person's settings.
    private var playlistClient: MusicPlaylistClient {
        MusicPlaylistClient(
            library: { try await MusicLibraryIndex.read() },
            request: { path, body in
                guard let url = URL(string: "https://api.music.apple.com" + path) else { throw URLError(.badURL) }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                if let body {
                    request.httpMethod = "POST"
                    request.httpBody = body
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
                let response = try await MusicDataRequest(urlRequest: request).response()
                guard 200 ..< 300 ~= response.urlResponse.statusCode else { throw URLError(.badServerResponse) }
                return response.data
            },
            areWritesEnabled: { self.areWritesEnabled() },
            creations: .shared,
            additions: .shared
        )
    }
}

// MARK: - Apple Music

/// A page of resources from the Apple Music API, with what the playlist tools read from them.
struct MusicCloudPage: Decodable {
    struct Resource: Decodable {
        struct Attributes: Decodable {
            struct PlayParameters: Decodable { var globalId: String? }

            var name: String?
            var dateAdded: String?
            var canEdit: Bool?
            var playParams: PlayParameters?
        }

        var id: String
        var type: String
        var attributes: Attributes?

        var canEdit: Bool { attributes?.canEdit ?? false }
    }

    var data: [Resource]
    var next: String?
}

extension MusicLibrarySnapshot {
    /// Returns the Apple Music playlist that is certain to be `playlist`:
    /// the only one with its global ID, or the only one with its name that was added within ten minutes of it.
    /// Returns `nil` when none is certain, because a song in the wrong playlist can't be taken out again.
    ///
    /// A name alone is never enough, because either side can lack a playlist that hasn't synced yet.
    /// `candidates` must be every playlist that Apple Music has.
    func match(_ playlist: Playlist, in candidates: [MusicCloudPage.Resource]) -> MusicCloudPage.Resource? {
        if let globalID = playlist.globalID {
            let same = candidates.filter { $0.attributes?.playParams?.globalId == globalID }
            // Apple Music can list a shared copy that can't be edited beside the user's own.
            let editable = same.filter(\.canEdit)
            let best = editable.isEmpty ? same : editable
            if !best.isEmpty { return best.count == 1 ? best[0] : nil }
        }
        guard let added = playlist.dateAdded else { return nil }
        func isClose(_ date: Date, to other: Date) -> Bool { abs(date.timeIntervalSince(other)) < 600 }
        // One without a date can't be ruled out, but it can't be verified either.
        let possible = candidates.compactMap { candidate -> (resource: MusicCloudPage.Resource, date: Date?)? in
            guard let attributes = candidate.attributes, attributes.name == playlist.name else { return nil }
            if let globalID = playlist.globalID, let other = attributes.playParams?.globalId, other != globalID {
                return nil
            }
            let date = attributes.dateAdded.flatMap { ISO8601DateFormatter.lenientDate(fromISO8601String: $0) }
            return date.map { isClose($0, to: added) } ?? true ? (candidate, date) : nil
        }
        guard possible.count == 1, let date = possible[0].date else { return nil }
        // Another playlist here with the name can be the one that Apple Music lists, unless its date rules it out.
        let isAmbiguous = playlists.contains {
            $0.id != playlist.id && $0.name == playlist.name && $0.kind != "folder"
                && isClose($0.dateAdded ?? date, to: date)
        }
        return isAmbiguous ? nil : possible[0].resource
    }
}

// MARK: - Changes

/// The playlists that `music_playlist_create` made, or may have made, in the last ten minutes,
/// and earlier ones that Apple Music made and no call has found in Music yet.
///
/// Music can take minutes to show a playlist that Apple Music made,
/// and a client that sees nothing new asks again.
/// While a record exists, a call with its name never makes another playlist,
/// also when iMCP was restarted in between.
actor MusicPlaylistCreations {
    struct Record: Codable, Equatable {
        let name: String
        let startedAt: Date
        /// The playlists that had this name before, so none of them is the new one.
        let earlierIDs: Set<String>
        /// The playlist's ID in Apple Music, once Apple Music confirmed it.
        var cloudID: String?
        /// The playlist's ID in Music, once Music showed it and it was checked against `cloudID`.
        var id: String?

        func isCurrent(at now: Date) -> Bool {
            now.timeIntervalSince(startedAt) < lifetime || (cloudID != nil && id == nil)
        }

        /// The playlists that Music shows since the creation and that can be the new one.
        ///
        /// Another device can make a playlist with the same name, and Music can show that one first,
        /// so even a single one still has to be checked against `cloudID`.
        func candidates(in library: MusicLibrarySnapshot) -> [MusicLibrarySnapshot.Playlist] {
            library.playlists.filter {
                $0.name == name && $0.kind == "user" && $0.parentID == nil && !earlierIDs.contains($0.id)
                    // One from an earlier creation that Music shows only now is at least ten minutes older.
                    && ($0.dateAdded ?? startedAt).timeIntervalSince(startedAt) > -lifetime / 2
            }
        }
    }

    static let shared = MusicPlaylistCreations()
    static let lifetime: TimeInterval = 600
    private static let defaultsKey = "musicPlaylistCreations"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var records: [Record] {
        get {
            defaults.data(forKey: Self.defaultsKey)
                .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.defaultsKey) }
    }

    func record(for name: String, now: Date = Date()) -> Record? {
        records.first { $0.name == name && $0.isCurrent(at: now) }
    }

    /// The record that a call waits on, also when it stopped being current during the wait.
    func awaitedRecord(for name: String) -> Record? {
        records.first { $0.name == name }
    }

    /// Records a creation, unless there is a recent one with its name.
    func begin(_ record: Record) -> Bool {
        guard self.record(for: record.name, now: record.startedAt) == nil else { return false }
        records = records.filter { $0.isCurrent(at: record.startedAt) } + [record]
        return true
    }

    func update(_ name: String, _ change: (inout Record) -> Void) {
        guard let index = records.firstIndex(where: { $0.name == name }) else { return }
        change(&records[index])
    }

    func forget(_ record: Record) {
        records.removeAll { $0 == record }
    }

    func cloudID(of id: String) -> String? {
        records.first { $0.id == id }?.cloudID
    }
}

/// The songs that `music_playlist_add_tracks` sent in the last ten minutes.
///
/// Apple Music takes a song at once, but Music can show it minutes later,
/// so a client that adds it again in the meantime would add it twice.
actor MusicPlaylistAdditions {
    /// What is known about the request that sent a song.
    enum State {
        case sending
        case taken
        case unconfirmed
    }

    private struct Key: Hashable {
        let playlistID: String
        let catalogID: String
    }

    private struct Entry {
        /// How often the playlist had the song before.
        let countBefore: Int
        let sentAt: Date
        var shownAt: Date?
        var state = State.sending
    }

    static let shared = MusicPlaylistAdditions()
    static let lifetime: TimeInterval = 600

    private var entries: [Key: Entry] = [:]

    /// Records the songs that a call is about to send, and returns the state of the ones that another call sent.
    ///
    /// This checks and records in one step, so that two calls at the same time can't both send a song.
    /// `counts` says how often the playlist had each song in a library read that began at `readAt`.
    func claim(
        _ catalogIDs: [String],
        playlistID: String,
        counts: [String: Int],
        readAt: Date,
        now: Date = Date()
    ) -> [String: State] {
        entries = entries.filter { now.timeIntervalSince($0.value.sentAt) < Self.lifetime }
        var onTheirWay: [String: State] = [:]
        for catalogID in catalogIDs {
            let key = Key(playlistID: playlistID, catalogID: catalogID)
            let count = counts[catalogID] ?? 0
            // A read that began before Music showed the song can't tell that it arrived.
            if let entry = entries[key], count <= entry.countBefore, entry.shownAt.map({ $0 >= readAt }) ?? true {
                onTheirWay[catalogID] = entry.state
            } else {
                entries[key] = Entry(countBefore: count, sentAt: now)
            }
        }
        return onTheirWay
    }

    func shown(_ catalogID: String, playlistID: String, at date: Date = Date()) {
        entries[Key(playlistID: playlistID, catalogID: catalogID)]?.shownAt = date
    }

    func state(of catalogID: String, playlistID: String) -> State? {
        entries[Key(playlistID: playlistID, catalogID: catalogID)]?.state
    }

    func update(_ catalogIDs: [String], playlistID: String, to state: State) {
        for catalogID in catalogIDs { entries[Key(playlistID: playlistID, catalogID: catalogID)]?.state = state }
    }

    /// Forgets songs that weren't sent after all.
    func release(_ catalogIDs: [String], playlistID: String) {
        for catalogID in catalogIDs { entries[Key(playlistID: playlistID, catalogID: catalogID)] = nil }
    }
}

/// The work of the playlist tools, with the steps that reach the library, Apple Music, or the settings
/// as closures, so that tests can run a whole call without them.
struct MusicPlaylistClient: Sendable {
    /// Reads the library on this Mac.
    var library: @Sendable () async throws -> MusicLibrarySnapshot
    /// Sends a request to the Apple Music API, a `POST` when it has a body, and returns the response's data.
    var request: @Sendable (_ path: String, _ body: Data?) async throws -> Data
    /// Whether Music's "Allow tools that make changes" setting is on.
    var areWritesEnabled: @Sendable () -> Bool
    var creations: MusicPlaylistCreations
    var additions: MusicPlaylistAdditions
    /// How long a call waits for Music to show a change.
    var patience: Duration = .seconds(20)
    var interval: Duration = .seconds(2)

    /// Sends a request that changes something.
    ///
    /// URLSession sends a `GET` again when its idle connection turns out to be dead, but not a `POST`, so a `GET` goes first.
    /// Nothing waits between the last check of the setting and the request itself.
    @discardableResult
    private func change(_ path: String, _ body: [String: Any]) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: body)
        _ = try? await request("/v1/me/storefront", nil)
        guard !Task.isCancelled else { throw MusicPlaylistError.notSent("the call was cancelled") }
        guard areWritesEnabled() else {
            throw MusicPlaylistError.notSent(
                "\"Allow tools that make changes\" was turned off for Music during the call"
            )
        }
        return try await request(path, body)
    }

    /// Whether a change that failed may still have reached Apple Music, and why it failed.
    private static func failure(_ error: any Error) -> (status: MusicPlaylistAddResult.Status, reason: String) {
        if case MusicPlaylistError.notSent = error { return (.notSent, error.localizedDescription) }
        let isRefusal = MusicService.libraryAddOutcome(error: error).0 == .failed
        let answer = (error as? MusicDataRequest.Error).map { "Apple Music answered HTTP \($0.status): \($0.title)." }
        return (isRefusal ? .failed : .unconfirmed, answer ?? error.localizedDescription)
    }

    /// Reads the library until `isShown` says that it has the change, or until the call has waited long enough.
    private func watchLibrary(until isShown: (MusicLibrarySnapshot) async -> Bool) async {
        let deadline = ContinuousClock.now + patience
        repeat {
            if let snapshot = try? await library(), await isShown(snapshot) { return }
            try? await Task.sleep(for: interval)
        } while !Task.isCancelled && ContinuousClock.now < deadline
    }

    // MARK: Creating

    func create(name: String, description: String?) async throws -> [String: Value] {
        if let earlier = await creations.record(for: name), try await isGone(earlier) {
            await creations.forget(earlier)
        }
        let earlierIDs = try await library().playlists.filter { $0.name == name }.map(\.id)
        let record = MusicPlaylistCreations.Record(name: name, startedAt: Date(), earlierIDs: Set(earlierIDs))
        let isNew = await creations.begin(record)

        var note: String?
        if isNew {
            var attributes = ["name": name]
            if let description, !description.isEmpty { attributes["description"] = description }
            do {
                let data = try await change("/v1/me/library/playlists", ["attributes": attributes])
                let cloudID = try? JSONDecoder().decode(MusicCloudPage.self, from: data).data.first?.id
                await creations.update(name) { $0.cloudID = cloudID }
            } catch {
                let (status, reason) = Self.failure(error)
                guard status == .unconfirmed else {
                    await creations.forget(record)
                    throw MusicPlaylistError.refused("\(reason) No playlist was created.")
                }
                // Apple Music may have made it, so the record stays and the library decides.
                note = "Apple Music didn't confirm the new playlist (\(reason)), so iMCP can't tell which one it is."
            }
        }

        var shown: MusicLibrarySnapshot.Playlist?
        await watchLibrary { library in
            // The record is gone when the call that made it was refused.
            guard let current = await creations.awaitedRecord(for: name) else { return true }
            shown = await verified(current, in: library)
            return shown != nil
        }
        guard let shown else {
            guard let current = await creations.awaitedRecord(for: name) else {
                throw MusicPlaylistError.refused(
                    "Another call with this name couldn't create the playlist. No playlist was created."
                )
            }
            let pending =
                current.cloudID == nil
                ? "\(note ?? "Apple Music hasn't confirmed the new playlist, so iMCP can't tell which one it is.") Look for it with music_playlists_list in a minute. For ten minutes after the first call, the same call doesn't make a second playlist."
                : "Apple Music made the playlist, but Music hasn't shown it yet, or shows one that iMCP can't verify as the new one. It arrives while Music is open. Make the same call again in a minute for its ID; that doesn't make a second playlist."
            return ["name": .string(name), "status": "pending", "note": .string(pending)]
        }
        await creations.update(name) { $0.id = shown.id }
        return [
            "id": .string(shown.id), "name": .string(name), "status": "created", "alreadyCreated": .bool(!isNew),
        ]
    }

    /// The playlist in Music that is certain to be the one that `record` made, or `nil` while there is none.
    private func verified(
        _ record: MusicPlaylistCreations.Record,
        in library: MusicLibrarySnapshot
    ) async -> MusicLibrarySnapshot.Playlist? {
        if let id = record.id { return library.playlists.first { $0.id == id } }
        let candidates = record.candidates(in: library)
        guard !candidates.isEmpty, let cloudID = record.cloudID,
            let cloud = try? await cloudPlaylists(including: cloudID, library: library)
        else { return nil }
        return candidates.first { library.match($0, in: cloud)?.id == cloudID }
    }

    /// Whether the playlist of an earlier creation was deleted or renamed since, so it doesn't count as already created.
    private func isGone(_ record: MusicPlaylistCreations.Record) async throws -> Bool {
        if let id = record.id {
            return try await !library().playlists.contains { $0.id == id && $0.name == record.name }
        }
        // Music has had time to show it, so ask Apple Music. Without a clear answer, it still counts.
        guard let cloudID = record.cloudID,
            Date().timeIntervalSince(record.startedAt) >= MusicPlaylistCreations.lifetime
        else { return false }
        do {
            let data = try await request("/v1/me/library/playlists/\(cloudID)", nil)
            let name = try JSONDecoder().decode(MusicCloudPage.self, from: data).data.first?.attributes?.name
            return name != nil && name != record.name
        } catch {
            return (error as? MusicDataRequest.Error)?.status == 404
        }
    }

    // MARK: Adding

    func add(trackIDs: [String], catalogIDs: [String], to playlistID: String) async throws -> MusicPlaylistAddAnswer {
        let readAt = Date()
        let library = try await library()
        guard let playlist = library.playlists.first(where: { $0.id == playlistID }) else {
            throw MusicPlaylistError.refused(
                "No playlist has the ID \(playlistID). Use music_playlists_list to find IDs."
            )
        }
        guard playlist.kind == "user" else {
            throw MusicPlaylistError.refused(
                "\"\(playlist.name)\" is a smart playlist, a folder, or a playlist that Music manages, so songs can't be added to it."
            )
        }

        var songs = trackIDs.map { id in
            let track = library.tracks[id]
            var song = MusicPlaylistAddResult(trackID: id, catalogID: track?.catalogID)
            song.title = track?.name
            song.artistName = track?.artist
            if track == nil {
                song.error = "Music has no track with this ID."
            } else if track?.catalogID == nil {
                song.error =
                    "Only the library has this song, not the Apple Music catalog, so iMCP can't add it. Add it in the Music app."
            }
            return song
        }
        songs += catalogIDs.map { MusicPlaylistAddResult(catalogID: $0) }
        func set(_ ids: some Collection<String>, _ change: (inout MusicPlaylistAddResult) -> Void) {
            for index in songs.indices where songs[index].catalogID.map(ids.contains) ?? false { change(&songs[index]) }
        }
        var answer: MusicPlaylistAddAnswer {
            .init(id: playlistID, name: playlist.name, trackCount: playlist.trackIDs.count, songs: songs)
        }

        var wanted: [String] = []
        for case let id? in songs.map(\.catalogID) where !wanted.contains(id) { wanted.append(id) }
        guard !wanted.isEmpty else { return answer }
        let cloudID = try await cloudID(of: playlist, in: library)
        let catalog = try await catalogSongs(wanted)
        set(wanted) { song in
            guard let entry = song.catalogID.flatMap({ catalog[$0] }) else {
                song.error =
                    "The Apple Music catalog for this account's country or region has no song with the ID \(song.catalogID ?? "")."
                return
            }
            song.title = entry.title
            song.artistName = entry.artistName
        }
        wanted.removeAll { catalog[$0] == nil }

        func counts(_ library: MusicLibrarySnapshot, _ trackIDs: [String]) -> [String: Int] {
            Dictionary(trackIDs.compactMap { library.tracks[$0]?.catalogID }.map { ($0, 1) }, uniquingKeysWith: +)
        }
        let before = counts(library, playlist.trackIDs)
        let onTheirWay = await additions.claim(wanted, playlistID: playlistID, counts: before, readAt: readAt)
        set(onTheirWay.keys) { $0.status = .pending }
        await send(wanted.filter { onTheirWay[$0] == nil }, to: playlistID, cloudID: cloudID, set)

        var trackCount = playlist.trackIDs.count
        if songs.contains(where: \.isAwaited) {
            await watchLibrary { library in
                guard let now = library.playlists.first(where: { $0.id == playlistID }) else { return false }
                trackCount = now.trackIDs.count
                let after = counts(library, now.trackIDs)
                for index in songs.indices where songs[index].isAwaited {
                    guard let id = songs[index].catalogID, after[id, default: 0] > before[id, default: 0] else {
                        continue
                    }
                    songs[index].status = .added
                    songs[index].playlistTrackID = now.trackIDs.last { library.tracks[$0]?.catalogID == id }
                    songs[index].error = nil
                    songs[index].note = nil
                    await additions.shown(id, playlistID: playlistID)
                }
                return !songs.contains(where: \.isAwaited)
            }
        }
        for (id, claimed) in onTheirWay {
            // The other call may have learned the outcome in the meantime.
            // It forgets a song only while sending it; later, the entry is gone because it is old.
            let state = await additions.state(of: id, playlistID: playlistID) ?? (claimed == .sending ? nil : claimed)
            set([id]) { song in
                guard song.status == .pending else { return }
                switch state {
                case .taken:
                    song.note =
                        "This song was sent to the playlist in the last ten minutes, and Music hasn't shown it yet, so it wasn't sent again."
                case .sending, .unconfirmed:
                    song.status = .unconfirmed
                    song.note =
                        "Another call sent this song in the last ten minutes, but Apple Music hasn't confirmed it, so it wasn't sent again."
                case nil:
                    song.status = .notSent
                    song.error = "Not sent, because another call was sending this song and couldn't. Try again."
                }
            }
        }
        for index in songs.indices where songs[index].status == .pending {
            if let id = songs[index].catalogID, before[id] != nil {
                songs[index].note =
                    "\(songs[index].note ?? "") The playlist already had this song, and Apple Music may not add a second copy."
            }
        }
        var seen: Set<String> = []
        for index in songs.indices {
            guard let id = songs[index].catalogID, !seen.insert(id).inserted else { continue }
            let note = "The call has this song more than once, and a call adds a song only once."
            songs[index].note = [songs[index].note, note].compactMap(\.self).joined(separator: " ")
        }
        var result = answer
        result.trackCount = trackCount
        return result
    }

    /// Sends songs in requests of up to 25, and sets each song's status by what happened to its own request.
    /// After a request that fails, the songs that are left aren't sent.
    private func send(
        _ catalogIDs: [String],
        to playlistID: String,
        cloudID: String,
        _ set: ([String], (inout MusicPlaylistAddResult) -> Void) -> Void
    ) async {
        for start in stride(from: 0, to: catalogIDs.count, by: 25) {
            let batch = Array(catalogIDs[start...].prefix(25))
            do {
                try await change(
                    "/v1/me/library/playlists/\(cloudID)/tracks",
                    ["data": batch.map { ["id": $0, "type": "songs"] }]
                )
                await additions.update(batch, playlistID: playlistID, to: .taken)
                set(batch) {
                    $0.status = .pending
                    $0.note =
                        "Apple Music took the song, but Music hasn't shown it yet. It arrives while Music is open."
                }
            } catch {
                let (status, reason) = Self.failure(error)
                let rest = Array(catalogIDs[start...].dropFirst(25))
                set(batch) {
                    $0.status = status
                    $0.error = reason
                }
                set(rest) {
                    $0.status = .notSent
                    $0.error = "Not sent, because an earlier request in this call stopped: \(reason)"
                }
                if status == .unconfirmed {
                    await additions.update(batch, playlistID: playlistID, to: .unconfirmed)
                    await additions.release(rest, playlistID: playlistID)
                } else {
                    await additions.release(batch + rest, playlistID: playlistID)
                }
                return
            }
        }
    }

    /// The titles and artists of the songs that the catalog has, by catalog ID.
    private func catalogSongs(_ ids: [String]) async throws -> [String: MusicService.CatalogLookupEntry] {
        let storefront = try JSONDecoder().decode(MusicCloudPage.self, from: await request("/v1/me/storefront", nil))
        guard let country = storefront.data.first?.id else {
            throw MusicPlaylistError.refused("Apple Music didn't say which country or region this account is in.")
        }
        let path = "/v1/catalog/\(country)/songs?ids=\(ids.joined(separator: ","))"
        return try MusicService.catalogLookupEntries(from: await request(path, nil))
    }

    /// The playlist's ID in Apple Music.
    private func cloudID(
        of playlist: MusicLibrarySnapshot.Playlist,
        in library: MusicLibrarySnapshot
    ) async throws -> String {
        let created = await creations.cloudID(of: playlist.id)
        let candidates: [MusicCloudPage.Resource]
        do {
            candidates = try await cloudPlaylists(including: created, library: library)
        } catch {
            throw MusicPlaylistError.refused(
                "iMCP couldn't read every playlist and folder from Apple Music, so it can't tell which one is \"\(playlist.name)\", and no songs were added. Try again in a minute. (\(error.localizedDescription))"
            )
        }
        guard let found = library.match(playlist, in: candidates), created == nil || created == found.id else {
            throw MusicPlaylistError.refused(
                "iMCP can't tell which Apple Music playlist is \"\(playlist.name)\", so no songs were added. If another playlist has the same name, rename one of them in Music. Otherwise, check that Sync Library is on, then try again in a minute."
            )
        }
        guard found.canEdit else {
            throw MusicPlaylistError.refused(
                "Apple Music doesn't let iMCP add songs to \"\(playlist.name)\", because it is shared or someone else made it. Add them in the Music app."
            )
        }
        return found.id
    }

    /// Every playlist in the cloud library, and the one with the ID `created`, which the list can lack at first.
    ///
    /// The list of playlists has only the ones at the top level, so this reads what is in each folder too.
    /// Throws when any part can't be read, because a missing playlist could make another one look like the only match.
    private func cloudPlaylists(
        including created: String?,
        library: MusicLibrarySnapshot
    ) async throws -> [MusicCloudPage.Resource] {
        func pages(from start: String) async throws -> [MusicCloudPage.Resource] {
            var resources: [MusicCloudPage.Resource] = []
            var path: String? = start
            while let current = path {
                let page = try JSONDecoder().decode(MusicCloudPage.self, from: await request(current, nil))
                resources += page.data
                path = page.next
            }
            return resources
        }
        var playlists = try await pages(from: "/v1/me/library/playlists?limit=100")
        let root = "p.playlistsroot"
        var folders = [root]
        var visited: Set<String> = []
        while let folder = folders.popLast() {
            guard visited.insert(folder).inserted else { continue }
            let children: [MusicCloudPage.Resource]
            do {
                children = try await pages(from: "/v1/me/library/playlist-folders/\(folder)/children?limit=100")
            } catch let error as MusicDataRequest.Error
                where error.status == 404 && folder == root
                && !library.playlists.contains(where: { $0.kind == "folder" })
            {
                // There is no root folder, and this Mac has no folders either.
                break
            }
            folders += children.filter { $0.type == "library-playlist-folders" }.map(\.id)
            playlists += children.filter { child in !playlists.contains { $0.id == child.id } }
        }
        if let created, !playlists.contains(where: { $0.id == created }) {
            playlists += try await pages(from: "/v1/me/library/playlists/\(created)")
        }
        return playlists.filter { $0.type == "library-playlists" }
    }
}
