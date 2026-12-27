import ArgumentParser
import MCP

/// `imcp capture`
struct CaptureCommand: ServiceCommand {
    static let serviceName = "Capture"
    static let configuration = CommandConfiguration(
        commandName: "capture",
        abstract: "Take a picture, record audio, or take a screenshot.",
        discussion: "iMCP shows a window on the Mac that asks you before each capture.",
        subcommands: [Photo.self, Audio.self, Screenshot.self]
    )

    enum ImageFormat: String, CaseIterable, ExpressibleByArgument {
        case jpeg, png
    }

    struct Photo: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Take a picture with the camera.",
            discussion: """
                Examples:
                  imcp capture photo -o photo.jpg
                  imcp capture photo --format png --delay 5 -o photo.png

                This uses the camera. iMCP shows a window on the Mac that asks you first.

                Tool: capture_take_picture
                """
        )
        static let uses = [
            ToolUse(
                "capture_take_picture",
                [
                    "format": "format", "quality": "quality", "preset": "preset", "device": "device",
                    "position": "position", "flash": "flash", "auto-exposure": "autoExposure",
                    "auto-focus": "autoFocus", "auto-white-balance": "autoWhiteBalance", "delay": "delay",
                ]
            )
        ]

        enum Preset: String, CaseIterable, ExpressibleByArgument {
            case photo, low, medium, high, hd1280x720, hd1920x1080, hd4K3840x2160
        }

        enum Device: String, CaseIterable, ExpressibleByArgument {
            case builtIn = "built-in"
            case continuity, external
            case deskView = "desk-view"
        }

        enum Position: String, CaseIterable, ExpressibleByArgument {
            case unspecified, back, front
        }

        enum Flash: String, CaseIterable, ExpressibleByArgument {
            case auto, on, off
        }

        @Option(help: "The picture's format. The default is jpeg.")
        var format: ImageFormat?

        @Option(help: "The quality of a JPEG, from 0 to 1. The default is 0.8.")
        var quality: Double?

        @Option(help: "The camera's quality preset. The default is photo.")
        var preset: Preset?

        @Option(help: "The kind of camera. The default is built-in.")
        var device: Device?

        @Option(help: "Which way the camera faces.")
        var position: Position?

        @Option(help: "Whether to use the flash. The default is auto.")
        var flash: Flash?

        @Flag(inversion: .prefixedNo, help: "Set the exposure automatically. This is on by default.")
        var autoExposure: Bool?

        @Flag(inversion: .prefixedNo, help: "Focus automatically. This is on by default.")
        var autoFocus: Bool?

        @Flag(inversion: .prefixedNo, help: "Set the white balance automatically. This is on by default.")
        var autoWhiteBalance: Bool?

        @Option(help: "How long to wait before the picture, in seconds, up to 60. The default is 1.")
        var delay: Double?

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
        }

        func call() -> ToolCall {
            Self.use.call([
                "format": format?.rawValue, "quality": quality, "preset": preset?.rawValue,
                "device": device?.rawValue, "position": position?.rawValue, "flash": flash?.rawValue,
                "auto-exposure": autoExposure, "auto-focus": autoFocus, "auto-white-balance": autoWhiteBalance,
                "delay": delay,
            ])
        }
    }

    struct Audio: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Record audio with the microphone.",
            discussion: """
                Examples:
                  imcp capture audio -o note.m4a
                  imcp capture audio --duration 30 --quality high -o note.m4a

                This uses the microphone. iMCP shows a window on the Mac that asks you first.

                Tool: capture_record_audio
                """
        )
        static let uses = [
            ToolUse("capture_record_audio", ["format": "format", "duration": "duration", "quality": "quality"])
        ]

        enum Format: String, CaseIterable, ExpressibleByArgument {
            case mp4, caf
        }

        enum Quality: String, CaseIterable, ExpressibleByArgument {
            case low, medium, high
        }

        @Option(help: "The recording's format. The default is mp4.")
        var format: Format?

        @Option(help: "How long to record, in seconds, from 1 to 300. The default is 10.")
        var duration: Double?

        @Option(help: "The recording's quality. The default is medium.")
        var quality: Quality?

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        /// The tool checks the duration too. This check reports a wrong one before the command connects.
        func validate() throws {
            try refuseJSON()
            guard (1 ... 300).contains(duration ?? 10) else {
                throw ValidationError("Give a --duration from 1 to 300 seconds.")
            }
        }

        func call() -> ToolCall {
            Self.use.call(["format": format?.rawValue, "duration": duration, "quality": quality?.rawValue])
        }
    }

    struct Screenshot: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Take a screenshot of a display, a window, or an app.",
            discussion: """
                Examples:
                  imcp capture screenshot -o screen.png
                  imcp capture screenshot --content-type window --window-id 1234 -o window.png
                  imcp capture screenshot --content-type application --bundle-id com.apple.Safari -o safari.png

                This records what is on the screen. iMCP shows a window on the Mac that asks you first.

                Tool: capture_take_screenshot
                """
        )
        static let uses = [
            ToolUse(
                "capture_take_screenshot",
                [
                    "content-type": "contentType", "format": "format", "quality": "quality",
                    "display-id": "displayId", "window-id": "windowId", "bundle-id": "bundleId",
                    "includes-cursor": "includesCursor",
                ]
            )
        ]

        enum ContentType: String, CaseIterable, ExpressibleByArgument {
            case display, window, application
        }

        enum Quality: String, CaseIterable, ExpressibleByArgument {
            case low, medium, high, max
        }

        @Option(help: "What to capture. The default is display.")
        var contentType: ContentType?

        @Option(help: "The screenshot's format. The default is png.")
        var format: ImageFormat?

        @Option(help: "The screenshot's quality and size. The default is medium.")
        var quality: Quality?

        @Option(help: "The display to capture. The default is the first one.")
        var displayId: UInt32?

        @Option(help: "The window to capture, with --content-type window.")
        var windowId: UInt32?

        @Option(help: "The app to capture, with --content-type application.")
        var bundleId: String?

        @Flag(inversion: .prefixedNo, help: "Show the pointer. This is on by default.")
        var includesCursor: Bool?

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        /// The tool ignores an identifier that doesn't fit the content type,
        /// so a window's identifier alone would capture the whole display.
        func validate() throws {
            try refuseJSON()
            let contentType = contentType ?? .display
            guard (windowId != nil) == (contentType == .window) else {
                throw ValidationError("Give --window-id and --content-type window together.")
            }
            guard (bundleId != nil) == (contentType == .application) else {
                throw ValidationError("Give --bundle-id and --content-type application together.")
            }
            guard displayId == nil || contentType == .display else {
                throw ValidationError("Give --display-id only with --content-type display.")
            }
        }

        func call() -> ToolCall {
            Self.use.call([
                "content-type": contentType?.rawValue, "format": format?.rawValue, "quality": quality?.rawValue,
                "display-id": displayId.map(Int.init), "window-id": windowId.map(Int.init), "bundle-id": bundleId,
                "includes-cursor": includesCursor,
            ])
        }
    }
}
