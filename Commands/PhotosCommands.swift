import ArgumentParser
import Foundation
import MCP

/// `imcp photos`
struct PhotosCommand: ServiceCommand {
    static let serviceName = "Photos"
    static let configuration = CommandConfiguration(
        commandName: "photos",
        abstract: "Find, see, and save photos and videos in the Photos library.",
        subcommands: [Albums.self, List.self, Image.self, ContactSheet.self, Analyze.self, Pick.self, Save.self]
    )

    enum MediaType: String, CaseIterable, ExpressibleByArgument {
        case photo, video
    }

    /// Returns the items of a list, one on each line.
    static func listText(for result: JSONText, style: TextStyle) -> String {
        guard let items = result["itemListElement"]?.elements else {
            return GenericText.format(result, style: style)
        }
        return IdentifiedText.list(items, key: "@id", omitting: ["@type"], style: style)
    }

    /// Returns what a list says about itself, and how to get the next page.
    static func listNotes(for result: JSONText) -> [String] {
        var notes: [String] = []
        if let description = result["description"]?.scalarText { notes.append(description) }
        if let cursor = result["nextCursor"]?.scalarText {
            notes += ResultNote.nextPage(flag: "--cursor", value: .string(cursor))
        } else if result["itemListElement"]?.elements?.isEmpty == true, result["cancelled"] != .bool(true) {
            notes.append("No results.")
        }
        return notes
    }

    // MARK: - Finding

    struct Albums: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "List albums and folders.",
            subcommands: [List.self]
        )

        struct List: NotedToolCommand {
            static let configuration = CommandConfiguration(
                abstract: "List the albums and folders at the top level, in a folder, or that match a name.",
                discussion: """
                    Examples:
                      imcp photos albums list
                      imcp photos albums list --folder Travel
                      imcp photos albums list --query beach --kind album --kind sharedAlbum

                    Tool: photos_albums_list
                    """
            )
            static let uses = [
                ToolUse(
                    "photos_albums_list",
                    ["folder": "folder", "query": "query", "kind": "kind", "limit": "limit", "cursor": "cursor"]
                )
            ]

            enum Kind: String, CaseIterable, ExpressibleByArgument {
                case album, sharedAlbum, smartAlbum, folder
            }

            @Option(help: "List what is in the folder with this name or identifier.")
            var folder: String?

            @Option(help: "List only names that contain this text, at every level unless you give --folder.")
            var query: String?

            @Option(help: "List only this kind. Repeat the flag for more.")
            var kind: [Kind] = []

            @Option(
                name: [.customShort("L"), .long],
                help: "The most items to list. The default is 100.",
                transform: PositiveNumber.parse
            )
            var limit: Int?

            @Option(help: "List the next page, with the cursor from the last one and the same flags.")
            var cursor: String?

            @OptionGroup var output: OutputOptions

            func call() -> ToolCall {
                Self.use.call([
                    "folder": folder, "query": query, "kind": kind.map(\.rawValue), "limit": limit, "cursor": cursor,
                ])
            }

            static func text(for result: JSONText, style: TextStyle) -> String {
                listText(for: result, style: style)
            }

            static func notes(for result: JSONText) -> [String] {
                listNotes(for: result)
            }
        }
    }

    struct List: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "List photos and videos, newest first.",
            discussion: """
                Examples:
                  imcp photos list --limit 10
                  imcp photos list --album Travel --start 2026-07-01 --end 2026-07-31
                  imcp photos list --subtype screenshot --subtype panorama --favorite
                  imcp photos list --latitude 45.52 --longitude -122.68 --radius 500

                This shows details and not images. See a photo with "imcp photos image".

                Tool: photos_fetch
                """
        )
        static let uses = [
            ToolUse(
                "photos_fetch",
                [
                    "album": "album", "start": "start", "end": "end", "media-type": "mediaType",
                    "subtype": "subtypes", "favorite": "favorite", "query": "query",
                    // One object holds the three.
                    "latitude": "near", "longitude": "near", "radius": "near",
                    "limit": "limit", "cursor": "cursor",
                ]
            )
        ]

        enum Subtype: String, CaseIterable, ExpressibleByArgument {
            case screenshot, livePhoto, panorama, hdr, depthEffect, animation, spatial
            case slomo, timelapse, screenRecording, cinematic
        }

        @Option(help: "List only items in the album with this name or identifier.")
        var album: String?

        @Option(help: "List items from this date on, in ISO 8601.")
        var start: String?

        @Option(help: "List items before this time, in ISO 8601. A date without a time includes that day.")
        var end: String?

        @Option(help: "List only photos or only videos.")
        var mediaType: MediaType?

        @Option(help: "List only items of this subtype. Repeat the flag for items of any of them.")
        var subtype: [Subtype] = []

        @Flag(help: "List only favorites.")
        var favorite = false

        @Option(help: "List only items with this text in the caption, keywords, or file name. Needs macOS 27.")
        var query: String?

        @Option(parsing: .unconditional, help: "With --longitude and --radius, list only items near this place.")
        var latitude: Double?

        @Option(parsing: .unconditional, help: "The longitude of the place, in degrees.")
        var longitude: Double?

        @Option(help: "The distance from the place, in meters.")
        var radius: Double?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most items to list. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "List the next page, with the cursor from the last one and the same flags.")
        var cursor: String?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            let given = [latitude, longitude, radius].compactMap { $0 }.count
            guard given == 0 || given == 3 else {
                throw ValidationError("Give --latitude, --longitude, and --radius together.")
            }
        }

        func call() -> ToolCall {
            var near: Value?
            if let latitude, let longitude, let radius {
                near = [
                    "latitude": .double(latitude), "longitude": .double(longitude), "radius": .double(radius),
                ]
            }
            return Self.use.call([
                "album": album, "start": start, "end": end, "media-type": mediaType?.rawValue,
                "subtype": subtype.map(\.rawValue), "favorite": favorite ? true : nil, "query": query,
                "latitude": near, "limit": limit, "cursor": cursor,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            listText(for: result, style: style)
        }

        static func notes(for result: JSONText) -> [String] {
            listNotes(for: result)
        }
    }

    struct Pick: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the photo picker on the Mac's screen, and list what the person chooses.",
            discussion: """
                Examples:
                  imcp photos pick
                  imcp photos pick --query "dog on a beach" --limit 5 --media-type photo

                This shows a window on the Mac's screen, and waits for a choice for up to 55 seconds.
                If the person cancels, the command exits with code 2.

                Tool: photos_pick
                """
        )
        static let uses = [
            ToolUse("photos_pick", ["query": "query", "limit": "limit", "media-type": "mediaType"])
        ]

        @Option(help: "The search text that the picker opens with. Needs macOS 27.")
        var query: String?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most items that the person can choose. The default is 1.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @Option(help: "Show only photos or only videos.")
        var mediaType: MediaType?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["query": query, "limit": limit, "media-type": mediaType?.rawValue])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            listText(for: result, style: style)
        }

        static func notes(for result: JSONText) -> [String] {
            listNotes(for: result)
        }

        static func failure(in result: JSONText) -> CommandFailure? {
            result["cancelled"] == .bool(true) ? CommandFailure(code: .cancelled, message: "Cancelled.") : nil
        }
    }

    // MARK: - Images

    struct Image: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a photo to a JPEG file.",
            discussion: """
                Examples:
                  imcp photos image 0A1B2C3D-0000-0000-0000-000000000000/L0/001 -o photo.jpg
                  imcp photos image 0A1B2C3D-0000-0000-0000-000000000000/L0/001 --max-dimension 4096 > photo.jpg

                "imcp photos list" shows identifiers. The image has no location or other metadata.

                Tool: photo_image_fetch
                """
        )
        static let uses = [
            ToolUse(
                "photo_image_fetch",
                ["id": "id", "max-dimension": "maxDimension", "original": "original"],
                constants: ["output": "image"]
            )
        ]

        @Argument(help: "The photo's identifier.")
        var id: String

        @Option(help: "The length of the image's longer edge, in pixels. The default is 1024, and the most is 4096.")
        var maxDimension: Int?

        @Flag(help: "Use the photo as it was before it was edited.")
        var original = false

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
        }

        func call() -> ToolCall {
            Self.use.call(["id": id, "max-dimension": maxDimension, "original": original ? true : nil])
        }
    }

    struct ContactSheet: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write several photos to one JPEG file, as a grid with a number for each.",
            discussion: """
                Examples:
                  imcp photos contact-sheet 0A1B2C3D-0000-0000-0000-000000000000/L0/001 \\
                    4E5F6A7B-0000-0000-0000-000000000000/L0/001 -o sheet.jpg

                "imcp photos list" shows identifiers. A sheet holds up to 30 photos.

                Tool: photos_contact_sheet
                """
        )
        static let uses = [
            ToolUse("photos_contact_sheet", ["id": "ids"], constants: ["output": "image"])
        ]

        @Argument(help: "The photos' identifiers, in the order to show them.")
        var id: [String]

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
        }

        func call() -> ToolCall {
            Self.use.call(["id": id])
        }
    }

    // MARK: - Analysis

    struct Analyze: NotedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find the objects, text, cats, and dogs in photos.",
            discussion: """
                Examples:
                  imcp photos analyze 0A1B2C3D-0000-0000-0000-000000000000/L0/001
                  imcp photos analyze 0A1B2C3D-0000-0000-0000-000000000000/L0/001 --feature text
                  imcp photos analyze 0A1B2C3D-0000-0000-0000-000000000000/L0/001 \\
                    4E5F6A7B-0000-0000-0000-000000000000/L0/001 --feature labels --feature animals

                "imcp photos list" shows identifiers. One command takes up to 30 photos.
                The number after a label or an animal is the confidence, from 0 to 1.
                For a video, this looks only at the still frame that Photos shows.
                The analysis runs on this Mac. It can take a minute or more the first time that it reads text.
                The text can include private information that a photo shows.

                Tool: photos_analyze
                """
        )
        static let uses = [ToolUse("photos_analyze", ["id": "ids", "feature": "features"])]

        enum Feature: String, CaseIterable, ExpressibleByArgument {
            case labels, text, animals
        }

        @Argument(help: "The photos' identifiers.")
        var id: [String]

        @Option(help: "What to find. Repeat it for more. Without it, the command finds all three.")
        var feature: [Feature] = []

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(["id": id, "feature": feature.map(\.rawValue)])
        }

        /// Prints a block for each photo: its identifier, and then what is in it, or why there is no result.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let photos = result["itemListElement"]?.elements else {
                return GenericText.format(result, style: style)
            }
            return photos.map { photo in
                let id = style.bold(TextStyle.singleLine(photo["@id"]?.scalarText ?? ""))
                let heading = photo["@type"]?.scalarText == "VideoObject" ? "\(id)  video" : id
                if let error = photo["error"]?.scalarText {
                    return "\(heading)\n  Error: \(TextStyle.singleLine(error))"
                }
                let lines = [
                    photo["labels"].map { "  Labels: \(names(in: $0))" },
                    photo["animals"].map { "  Animals: \(names(in: $0))" },
                    photo["text"]?.scalarText.map { textLines($0, isCut: photo["textTruncated"] == .bool(true)) },
                ]
                return ([heading] + lines.compactMap { $0 }).joined(separator: "\n")
            }.joined(separator: "\n\n")
        }

        /// Exits with a failure if there is a photo without a result.
        static func failure(in result: JSONText) -> CommandFailure? {
            let photos = result["itemListElement"]?.elements ?? []
            let count = photos.filter { $0["error"] != nil }.count
            guard count > 0 else { return nil }
            return CommandFailure(code: .failure, message: "There is no result for \(count) of \(photos.count) photos.")
        }

        private static func names(in list: JSONText) -> String {
            let names = (list.elements ?? []).map { item in
                [item["name"], item["confidence"]].compactMap { $0?.scalarText }.map(TextStyle.singleLine)
                    .joined(separator: " ")
            }
            return names.isEmpty ? "none" : names.joined(separator: ", ")
        }

        private static func textLines(_ text: String, isCut: Bool) -> String {
            guard !text.isEmpty else { return "  Text: none" }
            let lines = TextStyle.printable(text).split(separator: "\n", omittingEmptySubsequences: false)
            return ([isCut ? "  Text, cut because it is long:" : "  Text:"] + lines.map { "    \($0)" })
                .joined(separator: "\n")
        }
    }

    // MARK: - Saving

    struct Save: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Add a photo or video to the Photos library.",
            discussion: """
                Examples:
                  imcp photos save --input sunset.jpg
                  imcp photos save --input sunset.jpg --latitude 45.52 --longitude -122.68
                  imcp photos save Downloads/holiday.mov --date-created 2026-07-04T21:00:00

                This changes your library, without asking first, and each call adds a new item.
                --input reads a file on this Mac, up to 7 MB. For a larger file, give its path in a folder that
                you share with the Files service: the shared folder's name, then the path inside it.

                Tool: photos_save
                """
        )
        static let uses = [
            ToolUse(
                "photos_save",
                [
                    "path": "path", "input": "data", "filename": "filename", "date-created": "dateCreated",
                    // One object holds the two.
                    "latitude": "location", "longitude": "location",
                ]
            )
        ]

        /// The most bytes that the tool takes as data.
        static let maximumDataLength = 7 * 1024 * 1024

        @Argument(help: "A file in a shared folder: the shared folder's name, then the path inside it.")
        var path: String?

        @OptionGroup var input: InputOptions

        @Option(help: "The original file name that Photos keeps. The default is the file's own name.")
        var filename: String?

        @Option(help: "The date to show the item at, in ISO 8601. The default is the date in the file.")
        var dateCreated: String?

        @Option(parsing: .unconditional, help: "With --longitude, where the photo or video was taken, in degrees.")
        var latitude: Double?

        @Option(parsing: .unconditional, help: "The longitude of the place, in degrees.")
        var longitude: Double?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard (path != nil) != (input.path != nil) else {
                throw ValidationError("Give --input <file>, or the path of a file in a shared folder.")
            }
            guard (latitude == nil) == (longitude == nil) else {
                throw ValidationError("Give --latitude and --longitude together.")
            }
        }

        func call() throws -> ToolCall {
            var location: Value?
            if let latitude, let longitude {
                location = ["latitude": .double(latitude), "longitude": .double(longitude)]
            }
            var data: String?
            var filename = filename
            if let file = input.path {
                data = try encodedFile(at: file)
                if filename == nil, file != "-" { filename = URL(fileURLWithPath: file).lastPathComponent }
            }
            return Self.use.call([
                "path": path, "input": data, "filename": filename, "date-created": dateCreated, "latitude": location,
            ])
        }

        /// Returns the file's content in base64.
        private func encodedFile(at path: String) throws -> String {
            var encoded = ""
            // `call()` runs before the command reports its failures, so this reports a file that can't be read.
            try reportingFailures { environment in
                let data = try environment.readFile(path)
                guard data.count <= Self.maximumDataLength else {
                    throw CommandFailure(
                        code: .failure,
                        message: """
                            \(path) is larger than 7 MB. Move it to a folder that you share with the Files service, \
                            and give its path there without --input.
                            """
                    )
                }
                encoded = data.base64EncodedString()
            }
            return encoded
        }
    }
}
