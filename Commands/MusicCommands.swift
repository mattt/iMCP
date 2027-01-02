import ArgumentParser
import Foundation
import MCP

/// `imcp music`
struct MusicCommand: ServiceCommand {
    static let serviceName = "Music"
    static let configuration = CommandConfiguration(
        commandName: "music",
        abstract: "Control the Music app, search Apple Music, and read and add to your library.",
        subcommands: [
            Status.self, Play.self, Pause.self, Toggle.self, Next.self, Previous.self, Stop.self, Seek.self,
            Search.self, Playlists.self, Folders.self, Library.self,
        ]
    )

    struct Status: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show what is playing.",
            discussion: """
                Examples:
                  imcp music status
                  imcp music status --json | jq -r .title

                This opens Music if it isn't open.

                Tool: music_now_playing
                """
        )
        static let uses = [ToolUse("music_now_playing")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let state = result["state"]?.scalarText else { return GenericText.format(result, style: style) }
            guard state != "stopped" else { return "Nothing is playing." }
            func line(_ key: String) -> String { TextStyle.singleLine(result[key]?.scalarText ?? "") }
            // The tool says 0 when Music doesn't know the duration, as for a radio station.
            let duration = time(result["duration"]).flatMap { $0 == "0:00" ? nil : $0 }
            let times = [time(result["position"]), duration].compactMap { $0 }
            return [
                style.bold(line("title")),
                [line("artist"), line("album")].filter { !$0.isEmpty }.joined(separator: " - "),
                TextStyle.singleLine(state) + (times.isEmpty ? "" : " " + times.joined(separator: " of ")),
            ].filter { !$0.isEmpty }.joined(separator: "\n")
        }

        /// Returns a number of seconds as minutes and seconds.
        private static func time(_ value: JSONText?) -> String? {
            guard let text = value?.scalarText, let number = Double(text),
                let seconds = Int(exactly: number.rounded(.down))
            else { return nil }
            return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        }
    }
}

// MARK: - Playback

/// A command that calls `music_control` with one action.
protocol PlaybackCommand: ToolCommand {}

extension PlaybackCommand {
    /// Returns the configuration of a command that needs no input.
    fileprivate static func playback(_ name: String, _ abstract: String) -> CommandConfiguration {
        CommandConfiguration(
            commandName: name,
            abstract: abstract,
            discussion: """
                Examples:
                  imcp music \(name)

                This changes what the Mac plays, and opens Music if it isn't open.

                Tool: music_control
                """
        )
    }

    fileprivate static func use(action: String, _ properties: [String: String] = [:]) -> ToolUse {
        ToolUse("music_control", properties, constants: ["action": .string(action)])
    }

    static func text(for result: JSONText, style: TextStyle) -> String {
        result == .bool(true) ? "" : GenericText.format(result, style: style)
    }
}

extension MusicCommand {
    struct Play: PlaybackCommand {
        static let configuration: CommandConfiguration = playback("play", "Start playing, or continue after a pause.")
        static let uses = [use(action: "play")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Pause: PlaybackCommand {
        static let configuration: CommandConfiguration = playback("pause", "Pause the current track.")
        static let uses = [use(action: "pause")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Toggle: PlaybackCommand {
        static let configuration: CommandConfiguration = playback(
            "toggle",
            "Play if Music is paused, and pause if it's playing."
        )
        static let uses = [use(action: "playpause")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Next: PlaybackCommand {
        static let configuration: CommandConfiguration = playback("next", "Go to the next track.")
        static let uses = [use(action: "next")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Previous: PlaybackCommand {
        static let configuration: CommandConfiguration = playback("previous", "Go to the previous track.")
        static let uses = [use(action: "previous")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Stop: PlaybackCommand {
        static let configuration: CommandConfiguration = playback("stop", "Stop playing.")
        static let uses = [use(action: "stop")]
        @OptionGroup var output: OutputOptions
        func call() -> ToolCall { Self.use.call() }
    }

    struct Seek: PlaybackCommand {
        static let configuration = CommandConfiguration(
            abstract: "Go to a time in the current track.",
            discussion: """
                Examples:
                  imcp music seek 90

                This changes what the Mac plays, and opens Music if it isn't open.
                A time after the end of the track goes to the end.

                Tool: music_control
                """
        )
        static let uses = [use(action: "seek", ["seconds": "position"])]

        @Argument(help: "The time from the start of the track, in seconds.")
        var seconds: Double

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard seconds.isFinite, seconds >= 0 else {
                throw ValidationError("The time must be a number of seconds, 0 or more.")
            }
        }

        func call() -> ToolCall {
            Self.use.call(["seconds": seconds])
        }
    }
}

// MARK: - Catalog

extension MusicCommand {
    struct Search: LimitedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Search the Apple Music catalog.",
            discussion: """
                Examples:
                  imcp music search "Kind of Blue"
                  imcp music search "Miles Davis" --type albums --type artists --limit 5

                Each line ends with the identifier that "imcp music library add" takes.
                The first use can show a window that asks for access to Apple Music.

                Tool: music_catalog_search
                """
        )
        static let uses = [
            ToolUse(
                "music_catalog_search",
                [
                    "term": "term", "type": "types", "limit": "limit", "offset": "offset",
                    "include-top-results": "includeTopResults",
                ]
            )
        ]

        enum Kind: String, CaseIterable, ExpressibleByArgument {
            case songs, albums, artists, playlists, musicVideos, stations, topResults
        }

        @Argument(help: "The words to search for.")
        var term: String

        @Option(help: "What to search for. Repeat it for more. Without it: songs, albums, artists, and playlists.")
        var type: [Kind] = []

        @Option(
            name: [.customShort("L"), .long],
            help: "The most results to show of each type, from 1 to 50. The default is 10.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "The number of results of each type to skip.")
        var offset: Int?

        @Flag(help: "Show the top results of all types first.")
        var includeTopResults = false

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "term": term, "type": type.map(\.rawValue), "limit": limit, "offset": offset,
                "include-top-results": includeTopResults ? true : nil,
            ])
        }

        static let defaultLimit = 10
        static let maximumLimit: Int? = 50

        /// Returns the most results of one type, because the limit is for each type.
        static func count(in result: JSONText) -> Int {
            let types = (result.elements ?? []).map { $0["type"]?.scalarText ?? "" }
            return Dictionary(grouping: types) { $0 }.values.map(\.count).max() ?? 0
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let items = result.elements else { return GenericText.format(result, style: style) }
            return ColumnText.format(
                items.map { item in ["title", "artistName", "type", "id"].map { item[$0]?.scalarText ?? "" } },
                cutting: 2,
                style: style
            )
        }
    }
}

// MARK: - Library

extension MusicCommand {
    struct Playlists: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show and change your playlists.",
            subcommands: [List.self, View.self, Create.self, Add.self]
        )

        struct List: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List your playlists and playlist folders.",
                discussion: """
                    Examples:
                      imcp music playlists list

                    Each line ends with the identifier that "imcp music playlists view" takes.

                    Tool: music_playlists_list
                    """
            )
            static let uses = [ToolUse("music_playlists_list")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let playlists = result.elements else { return GenericText.format(result, style: style) }
                return ColumnText.format(playlists.map(MusicCommand.playlistRow), style: style)
            }
        }

        struct View: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the tracks of a playlist.",
                discussion: """
                    Examples:
                      imcp music playlists view 0123456789ABCDEF
                      imcp music playlists view 0123456789ABCDEF --limit 50 --offset 50

                    This opens Music if it isn't open.

                    Tool: music_playlist_tracks
                    """
            )
            static let uses = [
                ToolUse("music_playlist_tracks", ["id": "id", "limit": "limit", "offset": "offset"])
            ]

            @Argument(help: "The playlist's identifier, from \"imcp music playlists list\".")
            var id: String

            @Option(
                name: [.customShort("L"), .long],
                help: "The most tracks to show, from 1 to 500. The default is 100.",
                transform: PositiveNumber.parse
            )
            var limit: Int?

            @Option(help: "The number of tracks to skip.")
            var offset: Int?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["id": id, "limit": limit, "offset": offset])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                MusicCommand.trackText(for: result, style: style)
            }

            static func notes(for result: JSONText) -> [String] {
                MusicCommand.trackNotes(for: result)
            }
        }

        struct Create: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Create an empty playlist in your Music library.",
                discussion: """
                    Examples:
                      imcp music playlists create "Road Trip"
                      imcp music playlists create "Road Trip" --description "For the drive north"

                    This changes your library, on every device that syncs it.
                    The playlist is created at the top level of your library through Apple Music.

                    Tool: music_playlist_create
                    """
            )
            static let uses = [ToolUse("music_playlist_create", ["name": "name", "description": "description"])]

            @Argument(help: "The playlist's name.")
            var name: String

            @Option(help: "A description for the playlist.")
            var description: String?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call(["name": name, "description": description])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                let row = [
                    result["name"]?.scalarText ?? "",
                    result["status"]?.scalarText ?? "",
                    result["id"]?.scalarText ?? "",
                ]
                let line = ColumnText.format([row], style: TextStyle(usesColor: style.usesColor))
                guard let note = result["note"]?.scalarText else { return line }
                return line + "\n  " + TextStyle.singleLine(note)
            }
        }

        struct Add: ToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Add songs to the end of a playlist.",
                discussion: """
                    Examples:
                      imcp music playlists add 0123456789ABCDEF --catalog-id 1440650711
                      imcp music playlists add 0123456789ABCDEF --track-id 1A2B3C4D5E6F7A8B

                    This changes your playlist, on every device that syncs it.
                    Give --track-id (from "imcp music library list" or "imcp music playlists view"),
                    --catalog-id (from "imcp music search"), or both.
                    The exit code is 1 if any song failed, wasn't sent, or has an unknown outcome.

                    Tool: music_playlist_add_tracks
                    """
            )
            static let uses = [
                ToolUse(
                    "music_playlist_add_tracks",
                    ["id": "id", "track-id": "trackIDs", "catalog-id": "catalogIDs"]
                )
            ]

            @Argument(help: "The playlist's identifier, from \"imcp music playlists list\".")
            var id: String

            @Option(name: .customLong("track-id"), help: "The identifier of a track in your library.")
            var trackIDs: [String] = []

            @Option(name: .customLong("catalog-id"), help: "The identifier of a song in Apple Music.")
            var catalogIDs: [String] = []

            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard !trackIDs.isEmpty || !catalogIDs.isEmpty else {
                    throw ValidationError("Give at least one --track-id or --catalog-id.")
                }
            }

            func call() -> ToolCall {
                Self.use.call([
                    "id": id,
                    "track-id": trackIDs.isEmpty ? nil : trackIDs,
                    "catalog-id": catalogIDs.isEmpty ? nil : catalogIDs,
                ])
            }

            static func failure(in result: JSONText) -> CommandFailure? {
                let items = result.elements ?? []
                let done = items.filter { ["added", "pending"].contains($0["status"]?.scalarText) }.count
                guard done < items.count else { return nil }
                return CommandFailure(
                    code: .failure,
                    message: "Couldn't add \(items.count - done) of \(items.count) songs to the playlist."
                )
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let items = result.elements else { return GenericText.format(result, style: style) }
                return items.map { item in
                    let row = ["title", "artistName", "status", "id"].map { item[$0]?.scalarText ?? "" }
                    let line = ColumnText.format([row], style: TextStyle(usesColor: style.usesColor))
                    guard let error = item["error"]?.scalarText else { return line }
                    return line + "\n  " + TextStyle.singleLine(error)
                }.joined(separator: "\n")
            }
        }
    }

    struct Folders: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your playlist folders.",
            subcommands: [List.self]
        )

        struct List: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show your playlists in their folders, as a tree.",
                discussion: """
                    Examples:
                      imcp music folders list

                    Tool: music_folders_list
                    """
            )
            static let uses = [ToolUse("music_folders_list")]

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call()
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let folders = result["folders"]?.elements,
                    let playlists = result["topLevelPlaylists"]?.elements
                else { return GenericText.format(result, style: style) }
                let lines = folders.flatMap { tree($0, indentation: "", style: style) } + playlists.map(line)
                return lines.joined(separator: "\n")
            }

            static func notes(for result: JSONText) -> [String] {
                let folders = ResultNote.empty(result["folders"])
                return folders.isEmpty ? [] : ResultNote.empty(result["topLevelPlaylists"])
            }

            private static func tree(_ folder: JSONText, indentation: String, style: TextStyle) -> [String] {
                let name = TextStyle.singleLine(folder["name"]?.scalarText ?? "")
                let id = TextStyle.singleLine(folder["id"]?.scalarText ?? "")
                let inner = indentation + "  "
                return ["\(indentation)\(style.bold(name + "/"))  \(id)"]
                    + (folder["folders"]?.elements ?? []).flatMap { tree($0, indentation: inner, style: style) }
                    + (folder["playlists"]?.elements ?? []).map { inner + line(for: $0) }
            }

            private static func line(for playlist: JSONText) -> String {
                ColumnText.format([MusicCommand.playlistRow(for: playlist)], style: .plain)
            }
        }
    }

    struct Library: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the songs in your library, and add to it.",
            subcommands: [List.self, Add.self]
        )

        struct List: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the songs in your library, newest first.",
                discussion: """
                    Examples:
                      imcp music library list --limit 20
                      imcp music library list --artist "Nina Simone" --added-after 2026-01-01
                      imcp music library list --catalog-id 1440650428 --catalog-id 1440650711

                    A song must match every flag. The flags for text match any part of it.

                    Tool: music_library_tracks
                    """
            )
            static let uses = [
                ToolUse(
                    "music_library_tracks",
                    [
                        "added-after": "addedAfter", "added-before": "addedBefore", "artist": "artist",
                        "album": "album", "genre": "genre", "name": "name", "catalog-id": "catalogIDs",
                        "explicit": "explicit", "no-explicit": "explicit",
                        "include-playlist-only": "includePlaylistOnly", "limit": "limit", "offset": "offset",
                    ]
                )
            ]

            @Option(
                help: ArgumentHelp("Only songs added at this date or time, or later, in ISO 8601.", valueName: "date")
            )
            var addedAfter: String?

            @Option(help: ArgumentHelp("Only songs added before this date or time, in ISO 8601.", valueName: "date"))
            var addedBefore: String?

            @Option(help: "Text in the artist's name.")
            var artist: String?

            @Option(help: "Text in the album's title.")
            var album: String?

            @Option(help: "Text in the genre.")
            var genre: String?

            @Option(help: "Text in the song's title.")
            var name: String?

            @Option(
                name: .customLong("catalog-id"),
                help: ArgumentHelp("A song's identifier in Apple Music. Repeat it for more.", valueName: "id")
            )
            var catalogIDs: [String] = []

            @Flag(inversion: .prefixedNo, help: "Only songs that are explicit, or only songs that aren't.")
            var explicit: Bool?

            @Flag(help: "Include songs that are in playlists but not in the library.")
            var includePlaylistOnly = false

            @Option(
                name: [.customShort("L"), .long],
                help: "The most songs to show, from 1 to 1000. The default is 100.",
                transform: PositiveNumber.parse
            )
            var limit: Int?

            @Option(help: "The number of songs to skip.")
            var offset: Int?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call([
                    "added-after": addedAfter, "added-before": addedBefore, "artist": artist,
                    "album": album, "genre": genre, "name": name, "catalog-id": catalogIDs,
                    "explicit": explicit, "include-playlist-only": includePlaylistOnly ? true : nil,
                    "limit": limit, "offset": offset,
                ])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                MusicCommand.trackText(for: result, style: style)
            }

            static func notes(for result: JSONText) -> [String] {
                MusicCommand.trackNotes(for: result)
            }
        }

        struct Add: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "Add songs, albums, playlists, or music videos from Apple Music to your library.",
                discussion: """
                    Examples:
                      imcp music library add 1440650428 --type album
                      imcp music library add 1440650711 1440650712 --type song
                      imcp music library add --input items.json

                    This changes your library, on every device that syncs it. iMCP can't remove what it adds.
                    "imcp music search" shows the identifiers. The command adds at most 50 items.
                    The first use can show a window that asks for access to Apple Music.
                    The exit code is 1 if any item failed, wasn't sent, or has an unknown outcome.
                    Items of several types come from --input, as a JSON array, such as
                    [{"id": "1440650428", "type": "album"}, {"id": "1440650711", "type": "song"}].

                    Tool: music_library_add
                    """
            )
            static let uses = [ToolUse("music_library_add", ["id": "items", "type": "items", "input": "items"])]

            enum Kind: String, CaseIterable, ExpressibleByArgument {
                case song, album, playlist, musicVideo
            }

            @Argument(help: ArgumentHelp("The identifiers of the items in Apple Music.", valueName: "id"))
            var ids: [String] = []

            @Option(help: "What the identifiers are.")
            var type: Kind?

            /// A file with the items.
            @OptionGroup var input: InputOptions
            @OptionGroup var output: OutputOptions

            func validate() throws {
                guard ids.isEmpty != (input.path == nil), ids.isEmpty == (type == nil) else {
                    throw ValidationError("Give identifiers and their --type, or --input.")
                }
            }

            func call() throws -> ToolCall {
                if let items = try input.value() {
                    guard items.arrayValue != nil else {
                        throw ValidationError("The input must be a JSON array of objects with \"id\" and \"type\".")
                    }
                    return Self.use.call(["input": items])
                }
                let type = Value.string(type?.rawValue ?? "")
                return Self.use.call(["id": ids.map { Value.object(["id": .string($0), "type": type]) }])
            }

            static func failure(in result: JSONText) -> CommandFailure? {
                let items = result.elements ?? []
                let done = items.filter { ["added", "alreadyInLibrary"].contains($0["status"]?.scalarText) }.count
                guard done < items.count else { return nil }
                return CommandFailure(
                    code: .failure,
                    message: "Couldn't confirm \(items.count - done) of \(items.count) items in your library."
                )
            }

            /// Prints a line for each item with what happened to it, and the whole of any error under it.
            static func text(for result: JSONText, style: TextStyle) -> String {
                guard let items = result.elements else { return GenericText.format(result, style: style) }
                return items.map { item in
                    let row = ["title", "artistName", "status", "id"].map { item[$0]?.scalarText ?? "" }
                    let line = ColumnText.format([row], style: TextStyle(usesColor: style.usesColor))
                    guard let error = item["error"]?.scalarText else { return line }
                    return line + "\n  " + TextStyle.singleLine(error)
                }.joined(separator: "\n")
            }
        }
    }

    /// Returns the columns for a playlist or a folder.
    fileprivate static func playlistRow(for playlist: JSONText) -> [String] {
        let count = playlist["trackCount"]?.scalarText.map { $0 == "1" ? "1 track" : "\($0) tracks" }
        return [
            playlist["name"]?.scalarText ?? "", playlist["kind"]?.scalarText ?? "", count ?? "",
            playlist["id"]?.scalarText ?? "",
        ]
    }

    /// Returns the text for a page of tracks.
    fileprivate static func trackText(for result: JSONText, style: TextStyle) -> String {
        guard let tracks = result["tracks"]?.elements else { return GenericText.format(result, style: style) }
        return ColumnText.format(
            tracks.map { track in ["name", "artist", "album", "id"].map { track[$0]?.scalarText ?? "" } },
            cutting: 3,
            style: style
        )
    }

    fileprivate static func trackNotes(for result: JSONText) -> [String] {
        ResultNote.empty(result["tracks"]) + ResultNote.nextPage(flag: "--offset", value: result["nextOffset"])
    }
}
