import Foundation
import MusicKit
import iTunesLibrary

// Reading the Music library through the iTunesLibrary framework.
//
// Music's scripting interface has no catalog ID, explicit flag, or songs that are only in playlists.
// iTunesLibrary has all three, and lists the playlists in folders that scripting leaves out.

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
        /// The ID that Apple Music gives the playlist for sharing, when it has one.
        var globalID: String? = nil
    }

    let tracks: [String: Track]
    let playlists: [Playlist]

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
enum MusicLibraryError: ClientReadableError, CustomStringConvertible, Equatable {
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
                mediaKind: mediaKind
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
