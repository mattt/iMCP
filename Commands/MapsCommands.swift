import ArgumentParser
import Foundation
import MCP

/// `imcp maps`
struct MapsCommand: ServiceCommand {
    static let serviceName = "Maps"
    static let configuration = CommandConfiguration(
        commandName: "maps",
        abstract: "Find places and routes, and make map images.",
        subcommands: [Search.self, Explore.self, Directions.self, ETA.self, Image.self]
    )

    /// The kinds of places that the tools know, by the tools' names for them.
    enum Category: String, CaseIterable, ExpressibleByArgument {
        case airport, atm, bank, cafe, fire, gas, gym, hospital, hotel, laundry, library, museum, park, parking
        case pharmacy, police, restaurant, school, store, theater
    }

    /// A latitude and a longitude in one flag.
    struct Coordinates: ExpressibleByArgument, ToolInput {
        var latitude: Double
        var longitude: Double

        init?(argument: String) {
            let numbers = argument.split(separator: ",", omittingEmptySubsequences: false).map { part in
                Double(part.trimmingCharacters(in: .whitespaces))
            }
            guard numbers.count == 2, let latitude = numbers[0], let longitude = numbers[1],
                (-90 ... 90).contains(latitude), (-180 ... 180).contains(longitude)
            else { return nil }
            self.latitude = latitude
            self.longitude = longitude
        }

        var toolValue: Value? { ["latitude": .double(latitude), "longitude": .double(longitude)] }
    }

    struct Search: LimitedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Search for places and addresses.",
            discussion: """
                Examples:
                  imcp maps search "Powell's Books"
                  imcp maps search coffee --latitude 45.52 --longitude -122.68 --radius 1000

                Tool: maps_search
                """
        )
        static let uses = [
            ToolUse(
                "maps_search",
                [
                    "query": "query", "latitude": "region", "longitude": "region", "radius": "region",
                    "limit": "limit",
                ]
            )
        ]

        @Argument(help: "The name of a place, an address, or a kind of place.")
        var query: String

        @Option(
            parsing: .unconditional,
            help: "The latitude to search near, in degrees from -90 to 90. Results can be farther away."
        )
        var latitude: Double?

        @Option(parsing: .unconditional, help: "The longitude to search near, in degrees from -180 to 180.")
        var longitude: Double?

        @Option(help: "The distance from that place to search in, in meters. The default is 5000.")
        var radius: Double?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most places to show. The default is 30.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard (latitude == nil) == (longitude == nil), radius == nil || latitude != nil else {
                throw ValidationError("Give both --latitude and --longitude. --radius needs them.")
            }
        }

        func call() -> ToolCall {
            var region: [String: Value]?
            if let latitude, let longitude {
                region = ["latitude": .double(latitude), "longitude": .double(longitude)]
                region?["radius"] = radius.map(Value.double)
            }
            // The three flags for the region are parts of one property.
            return Self.use.call(["query": query, "latitude": region.map(Value.object), "limit": limit])
        }

        static let defaultLimit = 30

        static func count(in result: JSONText) -> Int {
            result.elements?.count ?? 0
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            MapsCommand.placeText(for: result, style: style)
        }
    }

    struct Explore: LimitedToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find places of one kind near a location.",
            discussion: """
                Examples:
                  imcp maps explore cafe --latitude 45.52 --longitude -122.68
                  imcp maps explore park --latitude 45.52 --longitude -122.68 --limit 5

                Tool: maps_explore
                """
        )
        static let uses = [
            ToolUse(
                "maps_explore",
                WeatherCommand.Coordinate.properties.merging([
                    "category": "category", "radius": "radius", "limit": "limit",
                ]) { $1 }
            )
        ]

        @Argument(help: "The kind of place.")
        var category: Category

        @OptionGroup var coordinate: WeatherCommand.Coordinate

        @Option(help: "The distance to search in, in meters. The default is 5000.")
        var radius: Double?

        @Option(
            name: [.customShort("L"), .long],
            help: "The most places to show. The default is 10.",
            transform: PositiveNumber.parse
        )
        var limit: Int?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call(
                coordinate.inputs.merging(["category": category.rawValue, "radius": radius, "limit": limit]) { $1 }
            )
        }

        static let defaultLimit = 10

        static func count(in result: JSONText) -> Int {
            result.elements?.count ?? 0
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            MapsCommand.placeText(for: result, style: style)
        }
    }

    struct Directions: ToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the steps of a route.",
            discussion: """
                Examples:
                  imcp maps directions --origin-address "Portland, OR" \\
                    --destination-address "Salem, OR"
                  imcp maps directions --origin-coordinates 45.52,-122.68 \\
                    --destination-address "Powell's Books" --transport-type walking

                For the travel time, or for transit, use "imcp maps eta".

                Tool: maps_directions
                """
        )
        static let uses = [
            ToolUse(
                "maps_directions",
                [
                    "origin-address": "originAddress", "origin-coordinates": "originCoordinates",
                    "destination-address": "destinationAddress", "destination-coordinates": "destinationCoordinates",
                    "transport-type": "transportType",
                ]
            )
        ]

        enum TransportType: String, CaseIterable, ExpressibleByArgument {
            case automobile, walking, any
        }

        @Option(help: ArgumentHelp("The address or name of the place to start at.", valueName: "address"))
        var originAddress: String?

        @Option(
            parsing: .unconditional,
            help: ArgumentHelp("The latitude and longitude to start at.", valueName: "latitude,longitude")
        )
        var originCoordinates: Coordinates?

        @Option(help: ArgumentHelp("The address or name of the place to go to.", valueName: "address"))
        var destinationAddress: String?

        @Option(
            parsing: .unconditional,
            help: ArgumentHelp("The latitude and longitude to go to.", valueName: "latitude,longitude")
        )
        var destinationCoordinates: Coordinates?

        @Option(help: "How to travel.")
        var transportType: TransportType?

        @OptionGroup var output: OutputOptions

        func validate() throws {
            guard (originAddress == nil) != (originCoordinates == nil) else {
                throw ValidationError("Give either --origin-address or --origin-coordinates.")
            }
            guard (destinationAddress == nil) != (destinationCoordinates == nil) else {
                throw ValidationError("Give either --destination-address or --destination-coordinates.")
            }
        }

        func call() -> ToolCall {
            Self.use.call([
                "origin-address": originAddress, "origin-coordinates": originCoordinates,
                "destination-address": destinationAddress, "destination-coordinates": destinationCoordinates,
                "transport-type": transportType?.rawValue,
            ])
        }

        /// Prints the start, the steps with their numbers, and the destination.
        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let places = result["itinerary"]?.elements, let destination = places.last else {
                return GenericText.format(result, style: style)
            }
            // The first step often has no instructions, only a location.
            let steps = places.dropLast().compactMap { $0["description"]?.scalarText }.filter { !$0.isEmpty }
            var lines: [String] = []
            if let name = result["name"]?.scalarText, !name.isEmpty {
                lines.append(style.bold("Route:") + " " + TextStyle.singleLine(name))
            }
            if let origin = result["tripOrigin"] {
                lines.append(style.bold("From:") + " " + MapsCommand.line(for: origin))
            }
            lines += steps.enumerated().map { "  \($0.offset + 1). \(TextStyle.singleLine($0.element))" }
            lines.append(style.bold("To:") + " " + MapsCommand.line(for: destination))
            return lines.joined(separator: "\n")
        }
    }

    struct ETA: ToolCommand {
        static let configuration = CommandConfiguration(
            commandName: "eta",
            abstract: "Estimate when a trip that starts now arrives.",
            discussion: """
                Examples:
                  imcp maps eta --origin-latitude 45.52 --origin-longitude -122.68 \\
                    --destination-latitude 45.59 --destination-longitude -122.60 \\
                    --transport-type transit

                Tool: maps_eta
                """
        )
        static let uses = [
            ToolUse(
                "maps_eta",
                [
                    "origin-latitude": "originLatitude", "origin-longitude": "originLongitude",
                    "destination-latitude": "destinationLatitude", "destination-longitude": "destinationLongitude",
                    "transport-type": "transportType",
                ]
            )
        ]

        enum TransportType: String, CaseIterable, ExpressibleByArgument {
            case automobile, walking, transit
        }

        @Option(parsing: .unconditional, help: "The latitude to start at, in degrees from -90 to 90.")
        var originLatitude: Double

        @Option(parsing: .unconditional, help: "The longitude to start at, in degrees from -180 to 180.")
        var originLongitude: Double

        @Option(parsing: .unconditional, help: "The latitude to go to, in degrees from -90 to 90.")
        var destinationLatitude: Double

        @Option(parsing: .unconditional, help: "The longitude to go to, in degrees from -180 to 180.")
        var destinationLongitude: Double

        @Option(help: "How to travel. The default is automobile.")
        var transportType: TransportType?

        @OptionGroup var output: OutputOptions

        func call() -> ToolCall {
            Self.use.call([
                "origin-latitude": originLatitude, "origin-longitude": originLongitude,
                "destination-latitude": destinationLatitude, "destination-longitude": destinationLongitude,
                "transport-type": transportType?.rawValue,
            ])
        }

        static func text(for result: JSONText, style: TextStyle) -> String {
            guard let departure = result["departureTime"]?.scalarText, let arrival = result["arrivalTime"]?.scalarText
            else { return GenericText.format(result, style: style) }
            return [("Departure:", departure), ("Arrival:", arrival)]
                .map { "\(style.bold($0.0)) \(TextStyle.singleLine(LocalTime.text($0.1)))" }.joined(separator: "\n")
        }
    }

    struct Image: FileToolCommand {
        static let configuration = CommandConfiguration(
            abstract: "Make an image of a map, as a PNG file.",
            discussion: """
                Examples:
                  imcp maps image --latitude 45.52 --longitude -122.68 \\
                    --latitude-delta 0.05 --longitude-delta 0.05 -o portland.png
                  imcp maps image --latitude 45.52 --longitude -122.68 \\
                    --latitude-delta 0.01 --longitude-delta 0.01 \\
                    --point-of-interest cafe -o cafes.png

                Tool: maps_generate
                """
        )
        static let uses = [
            ToolUse(
                "maps_generate",
                WeatherCommand.Coordinate.properties.merging([
                    "latitude-delta": "latitudeDelta", "longitude-delta": "longitudeDelta",
                    "width": "width", "height": "height", "map-type": "mapType",
                    "show-points-of-interest": "showPointsOfInterest", "point-of-interest": "showPointsOfInterest",
                    "show-buildings": "showBuildings",
                ]) { $1 }
            )
        ]

        enum MapType: String, CaseIterable, ExpressibleByArgument {
            case standard, satellite, hybrid, mutedStandard
        }

        /// The center of the map.
        @OptionGroup var coordinate: WeatherCommand.Coordinate

        @Option(help: "The height of the map, in degrees of latitude.")
        var latitudeDelta: Double

        @Option(help: "The width of the map, in degrees of longitude.")
        var longitudeDelta: Double

        @Option(help: "The width of the image, in pixels. The default is 1024.")
        var width: Int?

        @Option(help: "The height of the image, in pixels. The default is 1024.")
        var height: Int?

        @Option(help: "The style of the map. The default is standard.")
        var mapType: MapType?

        @Flag(help: "Show places of every kind.")
        var showPointsOfInterest = false

        @Option(help: ArgumentHelp("Show places of this kind. Repeat it for more.", valueName: "category"))
        var pointOfInterest: [Category] = []

        @Flag(help: "Show buildings.")
        var showBuildings = false

        @OptionGroup var file: FileOptions
        @OptionGroup(visibility: .hidden) var output: OutputOptions

        func validate() throws {
            try refuseJSON()
            guard !showPointsOfInterest || pointOfInterest.isEmpty else {
                throw ValidationError("Give --show-points-of-interest or --point-of-interest, not both.")
            }
        }

        func call() -> ToolCall {
            var inputs = coordinate.inputs
            inputs["latitude-delta"] = latitudeDelta
            inputs["longitude-delta"] = longitudeDelta
            inputs["width"] = width
            inputs["height"] = height
            inputs["map-type"] = mapType?.rawValue
            inputs["show-buildings"] = showBuildings ? true : nil
            // One property takes either every kind of place or a list.
            if showPointsOfInterest {
                inputs["show-points-of-interest"] = true
            } else {
                inputs["point-of-interest"] = pointOfInterest.map(\.rawValue)
            }
            return Self.use.call(inputs)
        }
    }

    // MARK: - Text

    /// Returns a line for each place with its name, address, telephone number, and coordinates.
    private static func placeText(for result: JSONText, style: TextStyle) -> String {
        guard let places = result.elements else { return GenericText.format(result, style: style) }
        return ColumnText.format(
            places.map { place in
                [
                    place["name"]?.scalarText ?? "", address(of: place) ?? "", place["telephone"]?.scalarText ?? "",
                    coordinates(of: place) ?? "",
                ]
            },
            cutting: 2,
            style: style
        )
    }

    /// Returns a place in one line.
    private static func line(for place: JSONText) -> String {
        [place["name"]?.scalarText, address(of: place), coordinates(of: place)]
            .compactMap { $0.map(TextStyle.singleLine) }.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private static func address(of place: JSONText) -> String? {
        guard let address = place["address"] else { return nil }
        return ["streetAddress", "addressLocality", "addressRegion", "postalCode", "addressCountry"]
            .compactMap { address[$0]?.scalarText }.joined(separator: ", ")
    }

    private static func coordinates(of place: JSONText) -> String? {
        guard let latitude = place["geo"]?["latitude"]?.scalarText,
            let longitude = place["geo"]?["longitude"]?.scalarText
        else { return nil }
        return "\(latitude),\(longitude)"
    }
}
