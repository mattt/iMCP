import Foundation
import MCP
import OSLog

// The Music tools for playlists, folders and the library.
// Playlist and library membership stay independent; see `MusicPlaylistWrites.swift`.

private let log = Logger.service("music")
private let writesNote =
    "Allowed only while \"Allow tools that make changes\" is on in iMCP's Music settings."
private let defaultLibraryLimit = 100
private let maximumLibraryLimit = 1000

private func iso(_ date: Date?) -> Value {
    date.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null
}

extension MusicService {
    @ToolBuilder var musicLibraryTools: [Tool] {
        Tool(
            name: "music_playlists_list",
            description:
                "List every playlist and folder in the user's Music library, including the ones inside folders, with each one's ID, kind (user, smart, folder or system), number of tracks, and parentID, the folder it is in. Pass an ID to music_playlist_tracks to read a playlist's tracks; music_folders_list shows the folders as a tree.",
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
            let snapshot = try await MusicLibraryIndex.read()
            let shown = snapshot.playlists.filter { $0.kind != "system" }
            func entry(_ playlist: MusicLibrarySnapshot.Playlist) -> Value {
                [
                    "id": .string(playlist.id), "name": .string(playlist.name), "kind": .string(playlist.kind),
                    "trackCount": .int(playlist.trackIDs.count),
                ]
            }
            func folder(_ playlist: MusicLibrarySnapshot.Playlist) -> Value {
                let children = shown.filter { $0.parentID == playlist.id }
                return [
                    "id": .string(playlist.id), "name": .string(playlist.name),
                    "parentID": playlist.parentID.map(Value.string) ?? .null,
                    "playlists": .array(children.filter { $0.kind != "folder" }.map(entry)),
                    "folders": .array(children.filter { $0.kind == "folder" }.map(folder)),
                ]
            }
            return [
                "folders": .array(shown.filter { $0.kind == "folder" && $0.parentID == nil }.map(folder)),
                "topLevelPlaylists": .array(shown.filter { $0.kind != "folder" && $0.parentID == nil }.map(entry)),
            ] as Value
        }

        Tool(
            name: "music_playlist_tracks",
            description:
                "Get the tracks of a playlist in the user's Music library, in playlist order, one page at a time. Each track has its ID, name, artist, album, duration, exact Apple Music catalogID, dateAdded (to the library, ISO 8601), contentRating (explicit or clean) and inLibrary (false for a song that is only in playlists). The result includes the playlist's total track count and nextOffset; pass nextOffset as offset to get the next page, until it is null.",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID, from music_playlists_list"),
                    "limit": .integer(
                        description: "Maximum number of tracks to return",
                        default: 100,
                        minimum: 1,
                        maximum: 500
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
                page.tracks = page.tracks.map { track in
                    guard let info = snapshot.tracks[track.id] else { return track }
                    var track = track
                    track.catalogID = info.catalogID
                    track.dateAdded = info.dateAdded.map { ISO8601DateFormatter().string(from: $0) }
                    track.contentRating = info.contentRating
                    track.inLibrary = info.inLibrary
                    return track
                }
            }
            return page
        }

        Tool(
            name: "music_library_tracks",
            description:
                "List the songs in the user's Music library, newest first, with filters. Each track has its ID, name, artist, album, genre, dateAdded (ISO 8601), exact Apple Music catalogID, contentRating (explicit or clean; absent when neither), explicit (true or false), inLibrary, and playlists: the playlists the user filled that it is in (smart playlists are left out). Songs that are only in playlists are left out unless includePlaylistOnly is true. Text filters match any part, ignoring case.",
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
                        items: .string()
                    ),
                    "explicit": .boolean(description: "Only explicit songs (true) or only songs that aren't (false)"),
                    "includePlaylistOnly": .boolean(
                        description: "Also list songs that are in playlists but not in the library",
                        default: false
                    ),
                    "limit": .integer(
                        description: "Maximum number of songs to return",
                        default: .int(defaultLibraryLimit),
                        minimum: 1,
                        maximum: maximumLibraryLimit
                    ),
                    "offset": .integer(description: "Number of matching songs to skip", default: 0, minimum: 0),
                ],
                additionalProperties: false
            ),
            annotations: .init(title: "List Library Songs", readOnlyHint: true, openWorldHint: false)
        ) { arguments in
            try await self.libraryTracks(arguments)
        }

        Tool(
            name: "music_playlist_create",
            description:
                "Create an empty playlist in the user's Music library, at the top level or in a folder, with an optional description. It is made through Apple Music, so it is in the cloud library at once and can take catalog songs and be reordered right away. Music allows several playlists with the same name, so check music_playlists_list first to avoid a second one. \(MusicCreations.toolNote) \(writesNote)",
            inputSchema: .object(
                properties: [
                    "name": .string(
                        description:
                            "The playlist's name, up to \(MusicPlaylistWrites.maximumNameLength) characters"
                    ),
                    "description": .string(description: "The playlist's description"),
                    "folderID": .string(description: "The folder to create it in, from music_folders_list"),
                    "allowDuplicate": .boolean(
                        description: "Make another playlist even if one with this name was just made in the same place"
                    ),
                ],
                required: ["name"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Create Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            guard let name = arguments["name"]?.stringValue else {
                throw MusicPlaylistWriteError.invalid("name is required")
            }
            let description = try arguments["description"]?.stringValue.map(MusicPlaylistWrites.validatedDescription)
            let folderID = try Self.optionalID(arguments["folderID"], name: "folderID")
            let validName = try MusicPlaylistWrites.validatedName(name)
            return try await MusicCreations.shared.create(
                .init(kind: "playlist", name: validName, folderID: folderID),
                again: arguments["allowDuplicate"]?.boolValue == true
            ) {
                try await self.createPlaylist(name: validName, description: description, folderID: folderID)
            }
        }

        Tool(
            name: "music_folder_create",
            description:
                "Create a playlist folder in the user's Music library, at the top level or inside another folder. It is made through Apple Music, so it stays when the library syncs. Move playlists into it with music_playlist_move; rename it with music_playlist_update. \(MusicCreations.toolNote) \(writesNote)",
            inputSchema: .object(
                properties: [
                    "name": .string(description: "The folder's name"),
                    "parentID": .string(description: "A folder to create it in, from music_folders_list"),
                    "allowDuplicate": .boolean(
                        description: "Make another folder even if one with this name was just made in the same place"
                    ),
                ],
                required: ["name"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Create Playlist Folder",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            guard let name = arguments["name"]?.stringValue else {
                throw MusicPlaylistWriteError.invalid("name is required")
            }
            let parentID = try Self.optionalID(arguments["parentID"], name: "parentID")
            let validName = try MusicPlaylistWrites.validatedName(name)
            return try await MusicCreations.shared.create(
                .init(kind: "folder", name: validName, folderID: parentID),
                again: arguments["allowDuplicate"]?.boolValue == true
            ) {
                try await self.createFolder(name: validName, parentID: parentID)
            }
        }

        Tool(
            name: "music_playlist_update",
            description:
                "Rename a playlist or folder, or set or clear a playlist's description. Give name, description, or both. The result has the playlist's name, description and track count. Music's scripting can't set playlist artwork, so there is no artwork option. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's or folder's ID"),
                    "name": .string(description: "The new name"),
                    "description": .string(description: "The new description; an empty string clears it"),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Update Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            let id = try Self.playlistID(from: arguments["id"])
            let name = try arguments["name"]?.stringValue.map(MusicPlaylistWrites.validatedName)
            let description = try arguments["description"]?.stringValue.map(MusicPlaylistWrites.validatedDescription)
            guard name != nil || description != nil else {
                throw MusicPlaylistWriteError.invalid("give name, description, or both")
            }
            let result = try await self.runPlaylistScript(
                MusicPlaylistScripts.update(playlistID: id, name: name ?? "", description: description)
            )
            guard result.numberOfItems >= 3 else {
                throw MusicPlaylistWriteError.scriptFailed("Music returned an unexpected answer")
            }
            return [
                "id": .string(id),
                "name": .string(result.atIndex(1)?.stringValue ?? ""),
                "description": .string(result.atIndex(2)?.stringValue ?? ""),
                "trackCount": .int(Int(result.atIndex(3)?.int32Value ?? 0)),
            ] as Value
        }

        Tool(
            name: "music_playlist_move",
            description:
                "Move playlists or folders into a folder, ones someone else made and the user added included. Music can't move a playlist out of a folder in place, so this tool doesn't do that. Each playlist gets its own result. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "ids": .array(
                        description: "The playlists and folders to move",
                        items: .string(),
                        minItems: 1,
                        maxItems: 100
                    ),
                    "folderID": .string(description: "The folder to move them into, from music_folders_list"),
                ],
                required: ["ids", "folderID"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Move Playlists",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            let ids = try MusicPlaylistWrites.validatedTrackIDs(from: arguments["ids"], name: "ids")
            let folderID = try MusicPlaylistWrites.validatedID(arguments["folderID"], name: "folderID")
            return try await self.movePlaylists(ids, to: folderID)
        }

        Tool(
            name: "music_playlist_add_tracks",
            description:
                "Add tracks to a playlist that the user filled themselves. Adding to a playlist never adds a song to the library. trackIDs are tracks Music already has, in the library or only in playlists, from music_playlist_tracks or music_library_tracks; IDs Music doesn't have are reported in notFound. catalogIDs are Apple Music catalog songs from music_catalog_search: each is added to the playlist by its exact catalog ID, through Apple Music (this needs an Apple Music subscription with Sync Library on), in the order given, and stays out of the library unless it was already there. Each song's result has its status (added, pending or failed), trackID, and inLibrary; libraryChanged marks a song that Music put in the library anyway. Up to \(MusicCatalogAdd.inlineLimit) catalog songs are handled before the call answers, waiting up to \(Int(MusicCatalogAdd.inlineWait.components.seconds)) seconds for Music to show them. More (up to \(MusicPlaylistWrites.maximumTracks)) or background: true starts a job and answers at once with a jobID; call again with only jobID to read its status. A job is forgotten when iMCP restarts. The result has the playlist's trackCount. A song the playlist already has is added again when Music allows it, and reported as alreadyInPlaylist when it doesn't. A catalog song sent in the last few minutes that Music hasn't shown yet isn't sent twice: it is reported as pending with notSentAgain. Smart playlists, folders, and playlists that Music manages can't be changed. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID, from music_playlists_list"),
                    "trackIDs": .array(
                        description:
                            "The persistent IDs of tracks Music has, from music_playlist_tracks or music_library_tracks. A catalog song ID given here is treated as one of catalogIDs",
                        items: .string(),
                        minItems: 1,
                        maxItems: MusicPlaylistWrites.maximumTracks
                    ),
                    "catalogIDs": .array(
                        description:
                            "The IDs of Apple Music catalog songs, from music_catalog_search results of type song. Give trackIDs, catalogIDs, or both",
                        items: .string(),
                        minItems: 1,
                        maxItems: MusicPlaylistWrites.maximumTracks
                    ),
                    "background": .boolean(
                        description:
                            "Answer at once with a jobID and add the catalog songs in the background. On by default above \(MusicCatalogAdd.inlineLimit) catalog songs"
                    ),
                    "jobID": .string(
                        description:
                            "Read the status of a job this tool started. Pass it alone, with no songs; nothing is added. A client that can only send id may pass the job's ID there"
                    ),
                ],
                required: [],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Add Tracks to Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            if let status = try await Self.jobStatus(arguments) { return status }
            let id = try Self.playlistID(from: arguments["id"])
            let wanted = try MusicPlaylistWrites.validatedAddition(
                trackIDs: arguments["trackIDs"],
                catalogIDs: arguments["catalogIDs"]
            )
            return try await self.addToPlaylist(
                id,
                trackIDs: wanted.tracks,
                catalogIDs: wanted.catalog,
                background: arguments["background"]?.boolValue
            )
        }

        Tool(
            name: "music_playlist_remove_tracks",
            description:
                "Remove tracks from a playlist that the user filled themselves, by track ID, as music_playlist_tracks lists them for that playlist. It removes every copy of each track from the playlist and never changes whether a song is in the library; a song that is only in this playlist is gone from Music once it is removed. IDs that aren't in the playlist are reported in notFound. The result has the playlist's trackCount. Smart playlists, folders, and playlists that Music manages can't be changed. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID, from music_playlists_list"),
                    "trackIDs": .array(
                        description:
                            "The persistent IDs of the tracks to remove, from music_playlist_tracks of this playlist",
                        items: .string(),
                        minItems: 1,
                        maxItems: MusicPlaylistWrites.maximumTracks
                    ),
                ],
                required: ["id", "trackIDs"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Remove Tracks from Playlist",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: false
            )
        ) { arguments in
            let id = try Self.playlistID(from: arguments["id"])
            let trackIDs = try MusicPlaylistWrites.validatedTrackIDs(from: arguments["trackIDs"])
            let result = try await self.runPlaylistEdit(
                MusicPlaylistScripts.removeTracks(playlistID: id, trackIDs: trackIDs),
                playlistID: id
            )
            return try MusicPlaylistResults.changed(from: result, playlistID: id, changedKey: "removed")
        }

        Tool(
            name: "music_playlist_replace_track",
            description:
                "Replace one track of a playlist with another, in the same position: a catalog song by its exact catalog ID, or a track Music already has. Give the track to replace by trackID, and position (1-based) as well if it is in the playlist more than once. The library is left as it was. Music has no way to put a track at a position, so the tracks after it are copied back in order, and Music records them as added to the playlist now. When Music is slow to show a catalog song, the result says pending and iMCP finishes the swap when the song arrives. The result has the new trackID, inLibrary, and the playlist's trackCount. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID"),
                    "trackID": .string(description: "The track to replace, from music_playlist_tracks"),
                    "position": .integer(description: "The 1-based position of the track to replace", minimum: 1),
                    "catalogID": .string(
                        description: "The catalog song to put in its place, from music_catalog_search"
                    ),
                    "newTrackID": .string(description: "A track Music has to put in its place"),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Replace Playlist Track",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: false
            )
        ) { arguments in
            try await self.replaceTrack(arguments)
        }

        Tool(
            name: "music_playlist_reorder",
            description:
                "Put a playlist's tracks in a new order: give trackIDs, every track of the playlist in the order wanted (a track that appears twice is listed twice), or sortBy. Tracks before the first one that moves stay put; the rest are copied back in the new order, and Music records them as added to the playlist now. The library is left as it was. The result has the playlist's trackCount. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID"),
                    "trackIDs": .array(
                        description: "Every track ID of the playlist, in the new order",
                        items: .string(),
                        minItems: 1
                    ),
                    "sortBy": .string(
                        description: "Sort by this instead of giving trackIDs",
                        enum: MusicPlaylistOrder.SortKey.allCases.map { .string($0.rawValue) }
                    ),
                    "descending": .boolean(description: "Sort from highest to lowest", default: false),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Reorder Playlist",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: false
            )
        ) { arguments in
            try await self.reorderPlaylist(arguments)
        }

        Tool(
            name: "music_playlist_remove_duplicates",
            description:
                "Remove the later copies of tracks that appear more than once in a playlist, keeping the first. With sameCatalogSong (on by default), two different tracks of the same catalog song count as copies. The library is left as it was. The result lists each copy removed, with its position, and the playlist's trackCount. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "id": .string(description: "The playlist's ID"),
                    "sameCatalogSong": .boolean(
                        description: "Also treat different tracks with the same catalog ID as copies",
                        default: true
                    ),
                ],
                required: ["id"],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Remove Duplicate Tracks",
                readOnlyHint: false,
                destructiveHint: true,
                openWorldHint: false
            )
        ) { arguments in
            try await self.removeDuplicates(arguments)
        }

        Tool(
            name: "music_library_add",
            description:
                "Add Apple Music catalog songs to the user's library, by exact catalog ID, without putting them in any playlist. Songs already in the library are reported as alreadyInLibrary. Up to \(MusicCatalogAdd.inlineLimit) songs are handled before the call answers; more (up to \(MusicPlaylistWrites.maximumTracks)) or background: true starts a job, and a call with only jobID reads its status. Each song's result has its status (added, alreadyInLibrary, pending or failed) and trackID. \(writesNote)",
            inputSchema: .object(
                properties: [
                    "catalogIDs": .array(
                        description: "The catalog song IDs, from music_catalog_search",
                        items: .string(),
                        minItems: 1,
                        maxItems: MusicPlaylistWrites.maximumTracks
                    ),
                    "background": .boolean(description: "Answer at once with a jobID"),
                    "jobID": .string(description: "Read the status of a job this tool started. Pass it alone"),
                ],
                additionalProperties: false
            ),
            annotations: .init(
                title: "Add Songs to Library",
                readOnlyHint: false,
                destructiveHint: false,
                openWorldHint: true
            )
        ) { arguments in
            if let status = try await Self.jobStatus(arguments) { return status }
            let ids = try MusicPlaylistWrites.validatedCatalogIDs(from: arguments["catalogIDs"])
            guard !ids.isEmpty else { throw MusicPlaylistWriteError.invalid("catalogIDs is required") }
            return try await self.addToLibrary(ids, background: arguments["background"]?.boolValue)
        }
    }
}

// MARK: - Work

extension MusicService {
    static func optionalID(_ value: Value?, name: String) throws -> String? {
        guard let value, !value.isNull, value.stringValue?.isEmpty == false else { return nil }
        return try MusicPlaylistWrites.validatedID(value, name: name)
    }

    func runPlaylistScript(_ call: NSAppleScript.Subroutine) async throws -> NSAppleEventDescriptor {
        guard let target = MusicPlaylistScripts.wakeTarget(of: call) else {
            return try await executeAppleScript(MusicPlaylistScripts.source, calling: call)
        }
        // Waking iCloud edits the playlist's description, which makes Music fetch a shared playlist again and
        // can undo a song edit made meanwhile.
        if await MusicCloudEdits.shared.mayHaveLostConnection(), await !MusicCloudLibrary.isShared(target) {
            // The change itself reports what is wrong with the playlist, if anything is.
            _ = try? await executeAppleScript(
                MusicPlaylistScripts.source,
                calling: MusicPlaylistScripts.wakeCloud(playlistID: target)
            )
        }
        let result = try await executeAppleScript(MusicPlaylistScripts.source, calling: call)
        await MusicCloudEdits.shared.edited()
        return result
    }

    /// Runs a script that changes which tracks a playlist holds, and notes when, so that catalog songs sent to the
    /// playlist through Apple Music wait for the change to reach iCloud. Music syncs script edits up and Apple Music
    /// adds down; when one of each reaches the same playlist within the sync window, one of them is lost (#84).
    /// So an edit is refused while catalog songs sent to the playlist are still on their way.
    /// With `changesTracks` false the script only checks the playlist, so it isn't an edit to wait for.
    func runPlaylistEdit(
        _ call: NSAppleScript.Subroutine,
        playlistID: String,
        changesTracks: Bool = true
    ) async throws -> NSAppleEventDescriptor {
        let waiting = await MusicCatalogAdd.InFlightSongs.shared.pendingCount(playlistID: playlistID)
        guard waiting == 0 else {
            throw MusicPlaylistWriteError.failed(
                "Apple Music is still adding \(waiting) catalog song\(waiting == 1 ? "" : "s") to this playlist, and a change made before they arrive can be lost. Try again once music_playlist_tracks shows them, or after a few minutes."
            )
        }
        let result = try await runPlaylistScript(call)
        if changesTracks {
            await MusicCatalogAdd.PlaylistEdits.shared.edited(playlistID)
            if await MusicCloudLibrary.isShared(playlistID) { try await requireKept(playlistID) }
        }
        return result
    }

    /// Watches a shared playlist through the sync that follows an edit. When Music's copy of the playlist is out of
    /// date, it takes the edit, sends Apple nothing and puts the old songs back seconds later.
    private func requireKept(_ playlistID: String) async throws {
        let edited = try await playlistTitles(playlistID)
        for _ in 0 ..< 5 {
            try await Task.sleep(for: .seconds(2))
            let now = try await playlistTitles(playlistID).titles
            guard now == edited.titles else {
                throw MusicPlaylistWriteError.failed(
                    "\"\(edited.name)\" is a shared playlist, and its songs changed again when Music synced: it had \(edited.titles.count) after the edit and has \(now.count) now. Music may have undone the edit, which happens when its copy of a shared playlist is out of date. Read the playlist to see what it has. If the edit is gone, ask the user to quit and reopen Music, then try again."
                )
            }
        }
        // Music can also make a change on this Mac only, when it has no record of the one song, and say nothing.
        guard let playlist = try? await MusicLibraryIndex.read().playlist(playlistID),
            let cloudID = try? await MusicCloudLibrary.cloudPlaylist(for: playlist, wait: .zero).id
        else { return }
        var counts: (here: Int, apple: Int)?
        for attempt in 0 ..< 6 {
            if attempt > 0 { try await Task.sleep(for: .seconds(5)) }
            let order = try await playlistOrder(playlistID).ids
            let tracks = try await MusicLibraryIndex.read().tracks
            guard let apple = try? await MusicCloudLibrary.trackCatalogIDs(cloudPlaylistID: cloudID).count
            else { return }
            // Songs that aren't from the catalog have no ID in either list.
            let here = order.count { tracks[$0]?.catalogID != nil }
            if here == apple { return }
            counts = (here, apple)
        }
        if let counts {
            throw MusicPlaylistWriteError.failed(
                "Music made the change to the shared playlist \"\(edited.name)\" on this Mac, but Apple's copy doesn't match yet: it has \(counts.apple) catalog songs and this Mac has \(counts.here). Don't repeat the change, which could apply it twice. Read the playlist again in a few minutes. If a song came back, the user can remove it in Music's own window."
            )
        }
    }

    /// A playlist's songs by title. Apple can swap a song for its own edition after an edit, which changes the
    /// track ID and the album but not the title.
    private func playlistTitles(_ id: String) async throws -> (name: String, titles: [String]) {
        let read = try MusicPlaylistResults.trackIDs(
            from: try await runPlaylistScript(MusicPlaylistScripts.trackTitles(playlistID: id))
        )
        return (read.name, read.ids)
    }

    /// A playlist's track IDs in order, as Music's scripting numbers positions.
    func playlistOrder(_ id: String) async throws -> (name: String, ids: [String]) {
        try MusicPlaylistResults.trackIDs(
            from: try await runPlaylistScript(MusicPlaylistScripts.trackIDs(playlistID: id))
        )
    }

    /// The status of a job, when the call asks only for that.
    static func jobStatus(_ arguments: [String: Value]) async throws -> Value? {
        // A client holding an older tool list can only send id, so a job's ID is taken there too.
        let asked =
            arguments["jobID"]?.stringValue
            ?? arguments["id"]?.stringValue.flatMap { $0.count == 8 ? $0 : nil }
        guard let jobID = asked, !jobID.isEmpty else { return nil }
        guard let job = await MusicCatalogAdd.Jobs.shared.job(jobID) else {
            throw MusicPlaylistWriteError.invalid(
                "no job has the ID \(jobID). Jobs are forgotten when iMCP restarts; read the playlist or library to see what was added"
            )
        }
        return job.value()
    }

    // MARK: Library

    func libraryTracks(_ arguments: [String: Value]) async throws -> Value {
        func text(_ key: String) -> String? {
            arguments[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        }
        func date(_ key: String) throws -> Date? {
            guard let raw = text(key) else { return nil }
            guard let parsed = ISO8601DateFormatter.parsedLenientISO8601Date(fromISO8601String: raw) else {
                throw MusicPlaylistWriteError.invalid("\(key) must be an ISO 8601 date or time")
            }
            return parsed.date
        }
        let after = try date("addedAfter")
        let before = try date("addedBefore")
        let catalogIDs = Set(try MusicPlaylistWrites.validatedCatalogIDs(from: arguments["catalogIDs"]))
        let explicit = arguments["explicit"]?.boolValue
        let includePlaylistOnly = arguments["includePlaylistOnly"]?.boolValue ?? false
        let limit =
            try arguments["limit"].map { value -> Int in
                guard let limit = Self.exactInt(from: value), (1 ... maximumLibraryLimit).contains(limit) else {
                    throw MusicPlaylistWriteError.invalid("limit must be an integer from 1 to \(maximumLibraryLimit)")
                }
                return limit
            } ?? defaultLibraryLimit
        let offset =
            try arguments["offset"].map { value -> Int in
                guard let offset = Self.exactInt(from: value), offset >= 0 else {
                    throw MusicPlaylistWriteError.invalid("offset must be a non-negative integer")
                }
                return offset
            } ?? 0

        let snapshot = try await MusicLibraryIndex.read()
        let memberships = snapshot.memberships
        func contains(_ field: String, _ key: String) -> Bool {
            guard let wanted = text(key) else { return true }
            return field.localizedCaseInsensitiveContains(wanted)
        }
        let matching = snapshot.tracks.values
            .filter { track in
                (includePlaylistOnly || track.inLibrary)
                    && after.map { (track.dateAdded ?? .distantPast) >= $0 } ?? true
                    && before.map { (track.dateAdded ?? .distantFuture) < $0 } ?? true
                    && contains(track.artist, "artist") && contains(track.album, "album")
                    && contains(track.genre, "genre") && contains(track.name, "name")
                    && (catalogIDs.isEmpty || track.catalogID.map(catalogIDs.contains) == true)
                    && explicit.map { ($0 == (track.contentRating == "explicit")) } ?? true
            }
            .sorted { ($0.dateAdded ?? .distantPast, $0.id) > ($1.dateAdded ?? .distantPast, $1.id) }
        let page = matching.dropFirst(offset).prefix(limit)
        let next = offset + limit < matching.count ? Value.int(offset + limit) : .null
        return [
            "total": .int(matching.count),
            "offset": .int(offset),
            "nextOffset": next,
            "libraryTrackCount": .int(snapshot.tracks.values.filter(\.inLibrary).count),
            "tracks": .array(
                page.map { track in
                    [
                        "id": .string(track.id), "name": .string(track.name), "artist": .string(track.artist),
                        "album": .string(track.album), "genre": .string(track.genre),
                        "dateAdded": iso(track.dateAdded),
                        "catalogID": track.catalogID.map(Value.string) ?? .null,
                        "contentRating": track.contentRating.map(Value.string) ?? .null,
                        "explicit": .bool(track.contentRating == "explicit"),
                        "inLibrary": .bool(track.inLibrary),
                        "playlists": .array(
                            (memberships[track.id] ?? []).map {
                                ["id": .string($0.id), "name": .string($0.name)] as Value
                            }
                        ),
                    ] as Value
                }
            ),
        ] as Value
    }

    func addToLibrary(_ catalogIDs: [String], background: Bool?) async throws -> Value {
        try await authorizeCatalogAccess()
        let job = await MusicCatalogAdd.Jobs.shared.start(
            playlistID: nil,
            songs: catalogIDs.map { MusicCatalogAdd.Song(catalogID: $0) }
        )
        if background ?? (catalogIDs.count > MusicCatalogAdd.inlineLimit) {
            Task.detached(priority: .userInitiated) {
                await self.runLibraryAdd(job: job.id, wait: MusicCatalogAdd.jobWait)
            }
            return job.value()
        }
        await runLibraryAdd(job: job.id, wait: MusicCatalogAdd.inlineWait)
        guard let finished = await MusicCatalogAdd.Jobs.shared.job(job.id) else { return job.value() }
        if let failure = finished.failure { throw MusicPlaylistWriteError.failed(failure) }
        var object = finished.value().objectValue ?? [:]
        object["catalog"] = .array(finished.songs.map { $0.value(finished: true) })
        object["jobID"] = nil
        object["status"] = nil
        return .object(object)
    }

    private func runLibraryAdd(job jobID: String, wait: Duration) async {
        await runJob(jobID) { progress in
            let clock = ContinuousClock()
            var mark = clock.now
            progress.songs = try await self.withCatalogDetails(progress.songs)
            var snapshot = try await MusicLibraryIndex.read()
            for index in progress.songs.indices where progress.songs[index].error == nil {
                if let track = snapshot.tracks.values.first(where: {
                    $0.catalogID == progress.songs[index].catalogID && $0.inLibrary
                }) {
                    progress.songs[index].alreadyInLibrary = true
                    progress.songs[index].inLibrary = true
                    progress.songs[index].trackID = track.id
                }
            }
            progress.timing["lookupSeconds"] = mark.seconds
            mark = clock.now
            let missing = progress.songs.filter(\.isAwaited).map(\.catalogID)
            let failures = await MusicCloudLibrary.addToLibrary(missing)
            for index in progress.songs.indices where failures[progress.songs[index].catalogID] != nil {
                progress.songs[index].error = failures[progress.songs[index].catalogID]
            }
            progress.timing["librarySeconds"] = mark.seconds
            mark = clock.now
            let deadline = clock.now + wait
            while progress.songs.contains(where: \.isAwaited), clock.now < deadline {
                try await Task.sleep(for: .seconds(2))
                snapshot = try await MusicLibraryIndex.read()
                for index in progress.songs.indices where progress.songs[index].isAwaited {
                    if let track = snapshot.tracks.values.first(where: {
                        $0.catalogID == progress.songs[index].catalogID && $0.inLibrary
                    }) {
                        progress.songs[index].trackID = track.id
                        progress.songs[index].addedToLibrary = true
                        progress.songs[index].inLibrary = true
                    }
                }
                await progress.save(nil)
            }
            progress.timing["waitSeconds"] = mark.seconds
        }
    }

    // MARK: Adding to a playlist

    func addToPlaylist(_ id: String, trackIDs: [String], catalogIDs: [String], background: Bool?) async throws
        -> Value
    {
        // Tracks that are only in playlists aren't in the library playlist, so the script copies them
        // from a playlist that holds them.
        var sources: [String] = trackIDs.map { _ in "" }
        if !trackIDs.isEmpty, let snapshot = try? await MusicLibraryIndex.read() {
            let memberships = snapshot.memberships
            sources = trackIDs.map { trackID in
                guard snapshot.tracks[trackID]?.inLibrary == false else { return "" }
                return memberships[trackID]?.first { $0.kind == "user" }?.id ?? ""
            }
        }
        // This also refuses a playlist that is missing or can't be changed before any catalog song is sent.
        let result = try await runPlaylistEdit(
            MusicPlaylistScripts.addTracks(playlistID: id, trackIDs: trackIDs, sourceIDs: sources),
            playlistID: id,
            changesTracks: !trackIDs.isEmpty
        )
        var changed = try MusicPlaylistResults.changed(from: result, playlistID: id, changedKey: "added")
        if let present = result.atIndex(6).map(MusicPlaylistResults.strings(ofList:)), !present.isEmpty,
            var object = changed.objectValue
        {
            object["alreadyInPlaylist"] = .array(present.map(Value.string))
            object["note"] =
                "The playlist already has the songs in alreadyInPlaylist, and Music didn't add a second copy."
            changed = .object(object)
        }
        guard !catalogIDs.isEmpty else { return changed }
        try await authorizeCatalogAccess()

        // A song sent moments ago that Music hasn't shown yet isn't sent again.
        let snapshot = try await MusicLibraryIndex.read()
        var counts: [String: Int] = [:]
        for trackID in snapshot.playlist(id)?.trackIDs ?? [] {
            if let catalogID = snapshot.tracks[trackID]?.catalogID { counts[catalogID, default: 0] += 1 }
        }
        let (sending, waiting) = await MusicCatalogAdd.InFlightSongs.shared.split(
            catalogIDs,
            playlistID: id,
            counts: counts
        )
        let notSentAgain = waiting.map { MusicCatalogAdd.InFlight.value(catalogID: $0.0, entry: $0.1) }
        guard !sending.isEmpty else {
            var object = changed.objectValue ?? [:]
            object["catalog"] = .array(notSentAgain)
            return .object(object)
        }

        let job = await MusicCatalogAdd.Jobs.shared.start(
            playlistID: id,
            songs: sending.map { MusicCatalogAdd.Song(catalogID: $0) }
        )
        await MusicCatalogAdd.InFlightSongs.shared.sent(sending, playlistID: id, counts: counts, jobID: job.id)
        // Songs sent right after a script edit wait for iCloud to have the edit, which can take minutes,
        // so they go out as a job.
        let waitsForSync = await MusicCatalogAdd.PlaylistEdits.shared.recentEdit(id) != nil
        if waitsForSync || (background ?? (sending.count > MusicCatalogAdd.inlineLimit)) {
            Task.detached(priority: .userInitiated) {
                await self.runPlaylistAdd(job: job.id, wait: MusicCatalogAdd.jobWait)
            }
            var object = job.value().objectValue ?? [:]
            object["name"] = changed.objectValue?["name"]
            object["trackCount"] = changed.objectValue?["trackCount"]
            if !trackIDs.isEmpty {
                object["added"] = changed.objectValue?["added"]
                object["notFound"] = changed.objectValue?["notFound"]
                object["alreadyInPlaylist"] = changed.objectValue?["alreadyInPlaylist"]
            }
            if !notSentAgain.isEmpty { object["notSentAgain"] = .array(notSentAgain) }
            if waitsForSync {
                object["note"] =
                    "This playlist was changed a moment ago, so the catalog songs wait until iCloud has that change before Apple Music adds them; otherwise one of the two changes can be lost. Check with jobID."
            }
            return Value.object(object)
        }
        await runPlaylistAdd(job: job.id, wait: MusicCatalogAdd.inlineWait)
        guard let finished = await MusicCatalogAdd.Jobs.shared.job(job.id), var object = changed.objectValue
        else { return changed }
        if let failure = finished.failure { throw MusicPlaylistWriteError.failed(failure) }
        let addedHere = finished.songs.filter(\.addedToPlaylist).compactMap(\.trackID)
        object["added"] = .array((changed.objectValue?["added"]?.arrayValue ?? []) + addedHere.map(Value.string))
        if let count = finished.trackCount {
            object["trackCountAfter"] = .int(count)
            object["trackCount"] = .int(count)
        }
        object["catalog"] = .array(finished.songs.map { $0.value(finished: true) } + notSentAgain)
        object["timing"] = .object(finished.timing.mapValues { .double(($0 * 10).rounded() / 10) })
        return Value.object(object)
    }

    private func runPlaylistAdd(job jobID: String, wait: Duration) async {
        guard let playlistID = await MusicCatalogAdd.Jobs.shared.job(jobID)?.playlistID else { return }
        await runJob(jobID) { progress in
            let clock = ContinuousClock()
            var mark = clock.now
            progress.songs = try await self.withCatalogDetails(progress.songs)
            progress.timing["catalogSeconds"] = mark.seconds

            mark = clock.now
            var snapshot = try await MusicLibraryIndex.read()
            guard let playlist = snapshot.playlist(playlistID) else {
                throw MusicPlaylistWriteError.noSuchPlaylist(playlistID)
            }
            let cloudID = try await MusicCloudLibrary.playlistID(for: playlist)
            progress.timing["lookupSeconds"] = mark.seconds

            mark = clock.now
            try await self.waitForCloudSync(playlistID: playlistID, cloudID: cloudID)
            progress.timing["cloudSyncSeconds"] = mark.seconds

            // Read after the wait, so tracks that a script edit just added aren't taken for arriving songs.
            snapshot = try await MusicLibraryIndex.read()
            let before = snapshot.playlist(playlistID)?.trackIDs ?? playlist.trackIDs
            // Whether each track Music links a song to was in the library before the add, so a song that
            // joins an existing library copy isn't reported as a library change.
            let libraryBefore = snapshot.tracks.mapValues(\.inLibrary)

            mark = clock.now
            let sending = progress.songs.filter { $0.error == nil }.map(\.catalogID)
            try await MusicCloudLibrary.appendToPlaylist(sending, cloudPlaylistID: cloudID)
            progress.timing["sendSeconds"] = mark.seconds
            await progress.save(nil)

            mark = clock.now
            let deadline = clock.now + wait
            // Apple Music takes a song that the playlist already has and can then add nothing. Once the others
            // are here, such a song gets a short while more, not the whole wait.
            let present = Set(before.compactMap { snapshot.tracks[$0]?.catalogID })
            var othersArrived: ContinuousClock.Instant?
            while true {
                try await Task.sleep(for: .seconds(2))
                snapshot = try await MusicLibraryIndex.read()
                let after = snapshot.playlist(playlistID)?.trackIDs ?? []
                let entries = MusicCatalogAdd.newEntries(before: before, after: after)
                let final = entries.count >= sending.count || clock.now >= deadline
                MusicCatalogAdd.assign(
                    &progress.songs,
                    entries: entries,
                    catalogID: { snapshot.tracks[$0]?.catalogID },
                    final: final
                )
                for index in progress.songs.indices {
                    if let trackID = progress.songs[index].trackID {
                        progress.songs[index].inLibraryBefore = libraryBefore[trackID] ?? false
                        progress.songs[index].inLibrary = snapshot.tracks[trackID]?.inLibrary
                    }
                }
                await MusicCatalogAdd.InFlightSongs.shared.arrived(
                    progress.songs.filter { $0.trackID != nil }.map(\.catalogID),
                    playlistID: playlistID
                )
                progress.timing["waitSeconds"] = mark.seconds
                let awaited = progress.songs.filter(\.isAwaited)
                if !awaited.isEmpty, awaited.allSatisfy({ present.contains($0.catalogID) }) {
                    let since = othersArrived ?? clock.now
                    othersArrived = since
                    if final || clock.now - since > .seconds(20) {
                        for index in progress.songs.indices where progress.songs[index].isAwaited {
                            progress.songs[index].alreadyInPlaylist = true
                        }
                        await MusicCatalogAdd.InFlightSongs.shared.arrived(
                            awaited.map(\.catalogID),
                            playlistID: playlistID
                        )
                    }
                }
                await progress.save(after.count)
                if final || !progress.songs.contains(where: \.isAwaited) { break }
            }
        }
    }

    /// Waits, after a script edit to the playlist, until the cloud copy lists the same songs in the same order as
    /// Music, which means iCloud has the edit, or until the edit is past the settle window.
    private func waitForCloudSync(playlistID: String, cloudID: String) async throws {
        let edits = MusicCatalogAdd.PlaylistEdits.shared
        while await edits.recentEdit(playlistID) != nil {
            // Music's scripting gives the order as it is now; the library index can lag a script edit by seconds.
            let order = try await playlistOrder(playlistID).ids
            let snapshot = try await MusicLibraryIndex.read()
            let local = order.compactMap { snapshot.tracks[$0]?.catalogID }
            let cloud = try? await MusicCloudLibrary.trackCatalogIDs(cloudPlaylistID: cloudID)
            if local == cloud {
                await edits.synced(playlistID)
                return
            }
            try await Task.sleep(for: .seconds(5))
        }
    }

    /// Titles and artists from the catalog, and an error for each ID the catalog doesn't have.
    private func withCatalogDetails(_ songs: [MusicCatalogAdd.Song]) async throws -> [MusicCatalogAdd.Song] {
        var songs = songs
        let catalog = try await MusicCloudLibrary.catalogSongs(songs.map(\.catalogID))
        for index in songs.indices {
            guard let song = catalog[songs[index].catalogID] else {
                songs[index].error = "No song in the Apple Music catalog has this ID."
                continue
            }
            songs[index].title = song.title
            songs[index].artistName = song.artistName
        }
        return songs
    }

    /// A job's songs and timings while its work runs.
    final class JobProgress {
        let jobID: String
        var songs: [MusicCatalogAdd.Song]
        var timing: [String: Double] = [:]

        init(jobID: String, songs: [MusicCatalogAdd.Song]) {
            self.jobID = jobID
            self.songs = songs
        }

        /// Saves the songs so a status call sees them, with the playlist's track count when known.
        func save(_ trackCount: Int?) async {
            let (songs, timing) = (self.songs, self.timing)
            await MusicCatalogAdd.Jobs.shared.update(jobID) { job in
                job.songs = songs
                job.timing = timing
                if let trackCount { job.trackCount = trackCount }
            }
        }
    }

    /// Runs a job's work, saving its songs as they change and marking it finished at the end.
    private func runJob(_ jobID: String, _ work: (JobProgress) async throws -> Void) async {
        let jobs = MusicCatalogAdd.Jobs.shared
        guard let job = await jobs.job(jobID) else { return }
        let progress = JobProgress(jobID: jobID, songs: job.songs)
        let started = ContinuousClock.now
        var failure: String?
        do {
            try await work(progress)
        } catch {
            failure = error.localizedDescription
        }
        progress.timing["totalSeconds"] = started.seconds
        let (songs, timing) = (progress.songs, progress.timing)
        await jobs.update(jobID) { job in
            job.songs = songs
            job.timing = timing
            job.isFinished = true
            job.finishedAt = Date()
            job.failure = failure
        }
    }

    // MARK: Creating

    func createPlaylist(name: String, description: String?, folderID: String?) async throws -> Value {
        var object: [String: Value] = ["name": .string(name), "trackCount": 0]
        if let description { object["description"] = .string(description) }
        let snapshot = try await MusicLibraryIndex.read()
        // Checked first, so a wrong folder doesn't leave a playlist at the top level.
        let folder = try folderID.map { try Self.folder($0, in: snapshot) }
        let before = Set(snapshot.playlists.map(\.id))
        var notes: [String] = []
        var cloudID: String?
        var parent: String?
        if let folder { parent = try await cloudFolderID(folder, in: snapshot) }
        var canUseAppleMusic = false
        do {
            try await authorizeCatalogAccess()
            canUseAppleMusic = true
            cloudID = try await MusicCloudLibrary.createPlaylist(
                name: name,
                description: description ?? "",
                parent: parent
            )
        } catch  where canUseAppleMusic {
            // The answer can be lost after the playlist was made, so making another one here could leave two.
            throw MusicPlaylistWriteError.failed(
                "Apple Music didn't confirm the new playlist (\(error.localizedDescription)). Look for \"\(name)\" with music_playlists_list in a minute, and create it again only if it isn't there."
            )
        } catch {
            notes.append(
                "Apple Music isn't available (\(error.localizedDescription)), so Music made the playlist on this Mac. Catalog songs and reordering need it in the cloud library."
            )
        }
        var id: String?
        if let cloudID {
            guard let shown = try await waitForNew(kind: "user", name: name, before: before) else {
                throw MusicPlaylistWriteError.failed(
                    "Apple Music made the playlist \"\(name)\" (cloud ID \(cloudID)), but Music hasn't shown it yet. Look for it with music_playlists_list in a minute rather than creating it again."
                )
            }
            id = shown
            await MusicCloudLibrary.IDs.shared.set(cloudID, for: shown)
            object["cloudID"] = .string(cloudID)
        } else {
            let result = try await runPlaylistScript(
                MusicPlaylistScripts.createPlaylist(name: name, description: description ?? "")
            )
            id = result.atIndex(1)?.stringValue
        }
        guard let id else { throw MusicPlaylistWriteError.scriptFailed("Music returned an unexpected answer") }
        object["id"] = .string(id)
        if let folderID {
            // The playlist exists by now, so a folder that didn't take is reported, not thrown: an error would
            // make the caller create it again.
            do {
                try await putInFolder(id, folderID: folderID)
                object["parentID"] = .string(folderID)
            } catch {
                object["parentID"] = .null
                notes.append(
                    "The playlist was made, but it is at the top level: \(error.localizedDescription) Move it with music_playlist_move rather than creating it again."
                )
            }
        }
        if !notes.isEmpty { object["note"] = .string(notes.joined(separator: " ")) }
        return .object(object)
    }

    func createFolder(name: String, parentID: String?) async throws -> Value {
        let snapshot = try await MusicLibraryIndex.read()
        let parentFolder = try parentID.map { try Self.folder($0, in: snapshot) }
        var object: [String: Value] = [
            "name": .string(name), "kind": "folder", "playlistCount": 0,
            "parentID": parentID.map(Value.string) ?? .null,
        ]
        // Music resets a folder that the cloud library doesn't have, so it is made there, as playlists are.
        let cloudID: String
        do {
            try await authorizeCatalogAccess()
            var parent: String?
            if let parentFolder {
                parent = try await cloudFolderID(parentFolder, in: snapshot)
                guard parent != nil else {
                    throw MusicPlaylistWriteError.failed("Apple Music couldn't be asked about the parent folder.")
                }
            }
            cloudID = try await MusicCloudLibrary.createFolder(name: name, parent: parent)
        } catch {
            throw MusicPlaylistWriteError.failed(
                "Apple Music couldn't make the folder (\(error.localizedDescription)). Nothing was created. A folder made only on this Mac can disappear when the library syncs, so iMCP doesn't make one."
            )
        }
        let before = Set(snapshot.playlists.map(\.id))
        guard let id = try await waitForNew(kind: "folder", name: name, before: before) else {
            throw MusicPlaylistWriteError.failed(
                "Apple Music made the folder \"\(name)\" (cloud ID \(cloudID)), but Music hasn't shown it yet. Look for it with music_folders_list in a minute rather than creating it again."
            )
        }
        await MusicCloudLibrary.IDs.shared.set(cloudID, for: id)
        object["id"] = .string(id)
        object["cloudID"] = .string(cloudID)
        return .object(object)
    }

    private static func folder(_ id: String, in snapshot: MusicLibrarySnapshot) throws
        -> MusicLibrarySnapshot.Playlist
    {
        guard let folder = snapshot.playlist(id), folder.kind == "folder" else {
            throw MusicPlaylistWriteError.invalid(
                "\(id) isn't a folder in Music, so nothing was created; see music_folders_list"
            )
        }
        return folder
    }

    /// The folder's ID in Apple Music, or nil when Apple Music can't be asked, such as without a subscription.
    ///
    /// Throws when Apple Music answers and doesn't have the folder. Music takes everything out of such a folder
    /// at its next sync, within a minute, so a move into it would look done and then be undone.
    private func cloudFolderID(
        _ folder: MusicLibrarySnapshot.Playlist,
        in snapshot: MusicLibrarySnapshot
    ) async throws -> String? {
        let sharesName = snapshot.playlists.count { $0.kind == "folder" && $0.name == folder.name } > 1
        let id: String?
        do {
            try await authorizeCatalogAccess()
            id = try await MusicCloudLibrary.folderID(for: folder, sharesName: sharesName)
        } catch {
            log.notice("Couldn't look up a folder in Apple Music: \(error.localizedDescription)")
            return nil
        }
        guard let id else {
            throw MusicPlaylistWriteError.failed(
                "The folder \"\(folder.name)\" exists only on this Mac, not in Apple Music, so Music would empty it at the next sync. Nothing was changed. Make a new folder with music_folder_create and use that one."
            )
        }
        return id
    }

    /// Waits for Music to show what Apple Music just made. Music only brings it down from iCloud while it's open.
    private func waitForNew(kind: String, name: String, before: Set<String>) async throws -> String? {
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(2))
            let found = try await MusicLibraryIndex.read().playlists.first {
                !before.contains($0.id) && $0.kind == kind && $0.name == name
            }
            if let found { return found.id }
        }
        return nil
    }

    /// Makes sure a playlist or folder is in a folder: it may be there already, or arrive there with the next sync.
    private func putInFolder(_ id: String, folderID: String) async throws {
        for attempt in 0 ..< 5 {
            if try await MusicLibraryIndex.read().playlist(id)?.parentID == folderID { return }
            if attempt < 4 { try await Task.sleep(for: .seconds(2)) }
        }
        try await moveByScript(id, to: folderID)
    }

    /// Moves a playlist or folder into a folder, and checks that Music did it.
    private func moveByScript(_ id: String, to folderID: String) async throws {
        let result = try await runPlaylistScript(
            MusicPlaylistScripts.moveIntoFolder(playlistID: id, folderID: folderID)
        )
        guard result.atIndex(3)?.stringValue?.caseInsensitiveCompare(folderID) == .orderedSame else {
            throw MusicPlaylistWriteError.failed("Music didn't put it in the folder.")
        }
    }

    /// Music resets a playlist that the cloud library doesn't have yet, undoing an order rebuilt in it.
    private func requireInCloud(_ id: String) async throws {
        guard let playlist = try await MusicLibraryIndex.read().playlist(id) else {
            throw MusicPlaylistWriteError.noSuchPlaylist(id)
        }
        // Apple Music gives a global ID only to a playlist it has.
        if playlist.globalID != nil { return }
        do {
            _ = try await MusicCloudLibrary.playlistID(for: playlist, wait: .zero)
        } catch MusicPlaylistWriteError.notEditable {
            // Apple Music has it, which is what matters here. Music's own script decides whether it can change.
            return
        } catch {
            throw MusicPlaylistWriteError.failed(
                "Music would undo a change to \"\(playlist.name)\" when it syncs, so nothing was changed. \(error.localizedDescription)"
            )
        }
    }

    // MARK: Order

    /// Puts the playlist in the order of `positions`, a permutation of 1...count, copying back only the
    /// tracks from the first one that moves.
    private func applyOrder(_ id: String, positions: [Int], expected: [String]) async throws
        -> (name: String, count: Int, moved: Int)
    {
        guard let first = positions.enumerated().first(where: { $0.element != $0.offset + 1 })?.offset else {
            let order = try await playlistOrder(id)
            return (order.name, order.ids.count, 0)
        }
        let tail = Array(positions[first...])
        let result = try MusicPlaylistResults.counts(
            from: try await runPlaylistEdit(
                MusicPlaylistScripts.rebuild(
                    playlistID: id,
                    fromPosition: first + 1,
                    positions: tail,
                    expected: expected
                ),
                playlistID: id
            )
        )
        return (result.name, result.after, tail.count)
    }

    func reorderPlaylist(_ arguments: [String: Value]) async throws -> Value {
        let id = try Self.playlistID(from: arguments["id"])
        try await requireInCloud(id)
        let current = try await playlistOrder(id)
        let positions: [Int]
        if let wanted = arguments["trackIDs"], !wanted.isNull {
            guard let items = wanted.arrayValue else {
                throw MusicPlaylistWriteError.invalid("trackIDs must be an array of track IDs")
            }
            let ids = try items.map { try MusicPlaylistWrites.validatedID($0, name: "each track ID") }
            positions = try MusicPlaylistOrder.positions(current: current.ids, wanted: ids)
        } else if let raw = arguments["sortBy"]?.stringValue {
            guard let key = MusicPlaylistOrder.SortKey(rawValue: raw) else {
                throw MusicPlaylistWriteError.invalid(
                    "sortBy must be one of \(MusicPlaylistOrder.SortKey.allCases.map(\.rawValue).joined(separator: ", "))"
                )
            }
            let snapshot = try await MusicLibraryIndex.read()
            positions = MusicPlaylistOrder.sorted(
                current: current.ids,
                by: key,
                descending: arguments["descending"]?.boolValue ?? false,
                tracks: snapshot.tracks
            )
        } else {
            throw MusicPlaylistWriteError.invalid("give trackIDs or sortBy")
        }
        let result = try await applyOrder(id, positions: positions, expected: current.ids)
        let after = try await playlistOrder(id)
        let expected = positions.map { current.ids[$0 - 1] }
        var object: [String: Value] = [
            "id": .string(id), "name": .string(result.name), "trackCount": .int(after.ids.count),
            "tracksCopied": .int(result.moved), "orderConfirmed": .bool(after.ids == expected),
        ]
        if after.ids != expected {
            object["note"] =
                "Music's order doesn't match the one asked for yet. Read the playlist again in a few seconds."
        }
        return .object(object)
    }

    func removeDuplicates(_ arguments: [String: Value]) async throws -> Value {
        let id = try Self.playlistID(from: arguments["id"])
        try await requireInCloud(id)
        let current = try await playlistOrder(id)
        let snapshot = try await MusicLibraryIndex.read()
        let positions = MusicPlaylistOrder.duplicatePositions(
            current: current.ids,
            sameCatalogSong: arguments["sameCatalogSong"]?.boolValue ?? true,
            tracks: snapshot.tracks
        )
        var count = current.ids.count
        if !positions.isEmpty {
            count =
                try MusicPlaylistResults.counts(
                    from: try await runPlaylistEdit(
                        MusicPlaylistScripts.deletePositions(
                            playlistID: id,
                            positions: positions,
                            expected: current.ids
                        ),
                        playlistID: id
                    )
                ).after
        }
        return [
            "id": .string(id), "name": .string(current.name),
            "trackCountBefore": .int(current.ids.count), "trackCount": .int(count),
            "removed": .array(
                positions.map { position in
                    let trackID = current.ids[position - 1]
                    let track = snapshot.tracks[trackID]
                    return [
                        "position": .int(position), "trackID": .string(trackID),
                        "name": .string(track?.name ?? ""), "artist": .string(track?.artist ?? ""),
                        "catalogID": track?.catalogID.map(Value.string) ?? .null,
                    ] as Value
                }
            ),
        ] as Value
    }

    func replaceTrack(_ arguments: [String: Value]) async throws -> Value {
        let id = try Self.playlistID(from: arguments["id"])
        let oldID = try Self.optionalID(arguments["trackID"], name: "trackID")
        let newTrackID = try Self.optionalID(arguments["newTrackID"], name: "newTrackID")
        let catalogID = arguments["catalogID"]?.stringValue?.trimmingCharacters(in: .whitespaces)
        guard (catalogID == nil) != (newTrackID == nil) else {
            throw MusicPlaylistWriteError.invalid("give catalogID or newTrackID, not both")
        }
        if let catalogID, !MusicPlaylistWrites.isCatalogID(catalogID) {
            throw MusicPlaylistWriteError.invalid("catalogID must be a song's numeric catalog ID")
        }
        var position = try arguments["position"].map { value -> Int in
            guard let position = Self.exactInt(from: value), position >= 1 else {
                throw MusicPlaylistWriteError.invalid("position must be a positive integer")
            }
            return position
        }

        try await requireInCloud(id)
        let current = try await playlistOrder(id)
        if let oldID {
            let found = current.ids.indices.filter { current.ids[$0] == oldID }.map { $0 + 1 }
            guard !found.isEmpty else {
                throw MusicPlaylistWriteError.invalid("trackID \(oldID) isn't in the playlist")
            }
            if let given = position {
                guard found.contains(given) else {
                    throw MusicPlaylistWriteError.invalid("trackID \(oldID) isn't at position \(given)")
                }
            } else if found.count > 1 {
                throw MusicPlaylistWriteError.invalid(
                    "trackID \(oldID) is in the playlist \(found.count) times, at positions \(found.map(String.init).joined(separator: ", ")); give position too"
                )
            } else {
                position = found[0]
            }
        }
        guard let position, position <= current.ids.count else {
            throw MusicPlaylistWriteError.invalid("give trackID or a position from 1 to \(current.ids.count)")
        }
        let replaced = current.ids[position - 1]

        // Put the new track at the end, then move it into place.
        var added: [String: Value] = [:]
        if let newTrackID {
            let changed = try MusicPlaylistResults.changed(
                from: try await addToPlaylist(id, trackIDs: [newTrackID], catalogIDs: [], background: false),
                playlistID: id
            )
            guard changed else { throw MusicPlaylistWriteError.invalid("Music has no track with ID \(newTrackID)") }
            added["trackID"] = .string(newTrackID)
        } else if let catalogID {
            let answer = try await addToPlaylist(id, trackIDs: [], catalogIDs: [catalogID], background: false)
            let (song, jobID) = try MusicCatalogAdd.replacement(catalogID, in: answer)
            guard song["trackID"] != nil else {
                // Apple Music took the song, but Music hasn't shown it. Finish the swap when it arrives, so it
                // doesn't stay at the end next to the old track.
                Task.detached(priority: .userInitiated) {
                    await self.finishReplacement(
                        id,
                        position: position,
                        before: current.ids,
                        catalogID: catalogID,
                        jobID: jobID
                    )
                }
                return [
                    "id": .string(id), "position": .int(position), "status": "pending",
                    "added": .object(song), "trackCount": .int(current.ids.count),
                    "note":
                        "Music hasn't shown the new song yet. When it arrives, within about \(Int(MusicCatalogAdd.jobWait.components.seconds / 60)) minutes, iMCP puts it at position \(position) and removes \(replaced). Don't replace or add it again; check with music_playlist_tracks.",
                ] as Value
            }
            added = song
        }
        let withNew = try await playlistOrder(id)
        let expectedNew = added["trackID"]?.stringValue
        guard Self.newEntryArrived(before: current.ids, after: withNew.ids),
            expectedNew == nil || withNew.ids.last == expectedNew
        else {
            throw MusicPlaylistWriteError.scriptFailed(
                "the playlist changed while the track was being added, so the old track was left in place. The new one is at the end."
            )
        }
        let (name, confirmed) = try await moveNewEntry(
            id,
            position: position,
            before: current.ids,
            withNew: withNew.ids
        )
        let after = try await playlistOrder(id)
        return [
            "id": .string(id), "name": .string(name), "position": .int(position),
            "removedTrackID": .string(replaced), "added": .object(added),
            "trackCount": .int(after.ids.count), "confirmed": .bool(confirmed),
        ] as Value
    }

    /// Whether `after` is `before` with one entry added at the end.
    static func newEntryArrived(before: [String], after: [String]) -> Bool {
        after.count == before.count + 1 && Array(after.prefix(before.count)) == before
    }

    /// Puts the playlist's last entry in place of the one at `position`, which is left out.
    private func moveNewEntry(
        _ id: String,
        position: Int,
        before: [String],
        withNew: [String]
    ) async throws -> (name: String, confirmed: Bool) {
        let count = withNew.count
        let tail = [count] + Array((position + 1) ..< count)
        let rebuilt = try MusicPlaylistResults.counts(
            from: try await runPlaylistEdit(
                MusicPlaylistScripts.rebuild(
                    playlistID: id,
                    fromPosition: position,
                    positions: tail,
                    expected: withNew
                ),
                playlistID: id
            )
        )
        let after = try await playlistOrder(id)
        return (rebuilt.name, after.ids.count == before.count && after.ids[position - 1] == withNew.last)
    }

    /// Waits for a replacement song that Music showed late, then moves it into place. Only an entry that is the
    /// requested catalog song counts, and only while Music's writes are still allowed: if the playlist changes in
    /// some other way, or another song arrives, the old track stays.
    private func finishReplacement(
        _ id: String,
        position: Int,
        before: [String],
        catalogID: String,
        jobID: String?
    ) async {
        // The job that sends the song can first wait minutes for iCloud, so the time to arrive starts after it.
        if let jobID {
            while let job = await MusicCatalogAdd.Jobs.shared.job(jobID) {
                if let problem = job.failure ?? job.songs.first(where: { $0.catalogID == catalogID })?.error {
                    log.notice(
                        "The song for a replacement in \(id, privacy: .public) wasn't added: \(problem, privacy: .public)"
                    )
                    return
                }
                if job.songs.contains(where: { $0.catalogID == catalogID && $0.alreadyInPlaylist }) {
                    log.notice("Music playlist \(id, privacy: .public) already has the replacement song; left it")
                    return
                }
                if job.isFinished { break }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now + MusicCatalogAdd.jobWait
        while clock.now < deadline {
            try? await Task.sleep(for: .seconds(3))
            guard let now = try? await playlistOrder(id).ids else { continue }
            if now == before { continue }
            guard Self.newEntryArrived(before: before, after: now), let newTrackID = now.last else {
                log.notice("Music playlist \(id, privacy: .public) changed while a replacement was pending; left it")
                return
            }
            // The library index can show a new track a few seconds after the playlist does.
            guard let arrived = try? await MusicLibraryIndex.read().tracks[newTrackID] else { continue }
            guard arrived.catalogID == catalogID else {
                log.notice(
                    "A different song reached Music playlist \(id, privacy: .public) while a replacement was pending; left it"
                )
                return
            }
            guard areWritesEnabled() else {
                log.notice("Music writes were turned off while a replacement was pending; left it")
                return
            }
            do {
                // The song is here, so it no longer holds back edits to the playlist, this one included.
                await MusicCatalogAdd.InFlightSongs.shared.arrived([catalogID], playlistID: id)
                let (_, confirmed) = try await moveNewEntry(id, position: position, before: before, withNew: now)
                log.notice(
                    "Finished a pending replacement in \(id, privacy: .public): \(confirmed ? "confirmed" : "unconfirmed")"
                )
            } catch {
                log.error(
                    "Couldn't finish a pending replacement in \(id, privacy: .public): \(error.localizedDescription)"
                )
            }
            return
        }
        log.notice("A pending replacement in \(id, privacy: .public) never arrived")
    }

    // MARK: Folders and deletes

    func movePlaylists(_ ids: [String], to folderID: String) async throws -> Value {
        let snapshot = try await MusicLibraryIndex.read()
        guard let folder = snapshot.playlist(folderID), folder.kind == "folder" else {
            throw MusicPlaylistWriteError.invalid("folderID \(folderID) isn't a folder; see music_folders_list")
        }
        _ = try await cloudFolderID(folder, in: snapshot)
        func ancestors(of id: String) -> [String] {
            var result: [String] = []
            var next = snapshot.playlist(id)?.parentID
            while let current = next, !result.contains(current) {
                result.append(current)
                next = snapshot.playlist(current)?.parentID
            }
            return result
        }
        var results: [Value] = []
        for id in ids {
            var object: [String: Value] = ["id": .string(id)]
            guard let playlist = snapshot.playlist(id) else {
                object["status"] = "failed"
                object["error"] = "No playlist or folder has this ID."
                results.append(.object(object))
                continue
            }
            object["name"] = .string(playlist.name)
            if playlist.parentID == folderID {
                object["status"] = "alreadyThere"
            } else if folderID == id || ancestors(of: folderID).contains(id) {
                object["status"] = "failed"
                object["error"] = "A folder can't go inside itself."
            } else {
                do {
                    try await moveByScript(id, to: folderID)
                    object["status"] = "moved"
                    object["parentID"] = .string(folderID)
                } catch {
                    object["status"] = "failed"
                    object["error"] = .string(error.localizedDescription)
                }
            }
            if playlist.kind != "folder" { object["trackCount"] = .int(playlist.trackIDs.count) }
            results.append(.object(object))
        }
        return ["folderID": .string(folderID), "results": .array(results)] as Value
    }

}

extension MusicPlaylistResults {
    /// Whether an add of library tracks added any.
    fileprivate static func changed(from value: Value, playlistID: String) throws -> Bool {
        !(value.objectValue?["added"]?.arrayValue ?? []).isEmpty
    }
}

extension ContinuousClock.Instant {
    fileprivate var seconds: Double {
        let passed = (ContinuousClock.now - self).components
        return Double(passed.seconds) + Double(passed.attoseconds) / 1e18
    }
}
