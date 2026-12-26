import ArgumentParser

/// `imcp weather`
struct WeatherCommand: ServiceCommand {
    static let serviceName = "Weather"
    static let configuration = CommandConfiguration(
        commandName: "weather",
        abstract: "Show the weather at a place.",
        subcommands: [Current.self, Daily.self, Hourly.self, Minute.self]
    )

    /// The place, which every weather command needs.
    struct Coordinate: ParsableArguments {
        /// The entries that each command adds to its ``ToolUse``.
        static let properties = ["latitude": "latitude", "longitude": "longitude"]

        @Option(parsing: .unconditional, help: "The latitude, in degrees from -90 to 90.")
        var latitude: Double

        @Option(parsing: .unconditional, help: "The longitude, in degrees from -180 to 180.")
        var longitude: Double

        var inputs: [String: (any ToolInput)?] { ["latitude": latitude, "longitude": longitude] }
    }

    struct Current: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the weather now.",
            discussion: """
                Examples:
                  imcp weather current --latitude 45.52 --longitude -122.68

                Tool: weather_current
                """
        )
        static let uses = [ToolUse("weather_current", Coordinate.properties)]

        @OptionGroup var coordinate: Coordinate
        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(coordinate.inputs)
        }
    }

    struct Daily: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the forecast for each day.",
            discussion: """
                Examples:
                  imcp weather daily --latitude 45.52 --longitude -122.68 --days 3

                Tool: weather_daily
                """
        )
        static let uses = [
            ToolUse("weather_daily", Coordinate.properties.merging(["days": "days"]) { $1 })
        ]

        @OptionGroup var coordinate: Coordinate

        @Option(help: "The number of days.", transform: PositiveNumber.parse)
        var days: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(coordinate.inputs.merging(["days": days]) { $1 })
        }
    }

    struct Hourly: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the forecast for each hour.",
            discussion: """
                Examples:
                  imcp weather hourly --latitude 45.52 --longitude -122.68 --hours 6

                Tool: weather_hourly
                """
        )
        static let uses = [
            ToolUse("weather_hourly", Coordinate.properties.merging(["hours": "hours"]) { $1 })
        ]

        @OptionGroup var coordinate: Coordinate

        @Option(help: "The number of hours.", transform: PositiveNumber.parse)
        var hours: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(coordinate.inputs.merging(["hours": hours]) { $1 })
        }
    }

    struct Minute: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the chance of rain or snow for each minute.",
            discussion: """
                Examples:
                  imcp weather minute --latitude 45.52 --longitude -122.68 --minutes 30

                Tool: weather_minute
                """
        )
        static let uses = [
            ToolUse("weather_minute", Coordinate.properties.merging(["minutes": "minutes"]) { $1 })
        ]

        @OptionGroup var coordinate: Coordinate

        @Option(help: "The number of minutes.", transform: PositiveNumber.parse)
        var minutes: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(coordinate.inputs.merging(["minutes": minutes]) { $1 })
        }
    }
}
