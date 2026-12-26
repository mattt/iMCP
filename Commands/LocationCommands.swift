import ArgumentParser

/// `imcp location`
struct LocationCommand: ServiceCommand {
    static let serviceName = "Location"
    static let configuration = CommandConfiguration(
        commandName: "location",
        abstract: "Find where you are, and convert addresses and coordinates.",
        subcommands: [Current.self, Geocode.self]
    )

    struct Current: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show your current location.",
            discussion: """
                Examples:
                  imcp location current
                  imcp location current --json | jq .latitude

                Tool: location_current
                """
        )
        static let uses = [ToolUse("location_current")]

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call()
        }
    }

    struct Geocode: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Convert an address to coordinates, or coordinates to an address.",
            discussion: """
                Examples:
                  imcp location geocode "1 Infinite Loop, Cupertino, CA"
                  imcp location geocode --latitude 37.33 --longitude -122.03

                Tools: location_geocode for an address, location_reverse-geocode for coordinates
                """
        )
        static let forward = ToolUse("location_geocode", ["address": "address"])
        static let reverse = ToolUse(
            "location_reverse-geocode",
            ["latitude": "latitude", "longitude": "longitude"]
        )
        static let uses = [forward, reverse]

        @Argument(help: "A postal address.")
        var address: String?

        @Option(parsing: .unconditional, help: "The latitude, in degrees from -90 to 90.")
        var latitude: Double?

        @Option(parsing: .unconditional, help: "The longitude, in degrees from -180 to 180.")
        var longitude: Double?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            let hasCoordinate = latitude != nil || longitude != nil
            guard (address != nil) != hasCoordinate, (latitude == nil) == (longitude == nil) else {
                throw ValidationError("Give an address, or both --latitude and --longitude.")
            }
        }

        func call() -> ToolCall {
            if let address { return Self.forward.call(["address": address]) }
            return Self.reverse.call(["latitude": latitude, "longitude": longitude])
        }
    }
}
