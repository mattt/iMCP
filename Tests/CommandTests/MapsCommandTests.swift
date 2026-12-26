import Foundation
import MCP
import XCTest

final class MapsCommandTests: XCTestCase {
    private let place = ["--latitude", "45.5", "--longitude", "-122.6"]
    private let placeArguments: [String: Value] = ["latitude": .double(45.5), "longitude": .double(-122.6)]

    private func call(_ arguments: [String]) throws -> ToolCall {
        let command = try Root.parseAsRoot(["maps"] + arguments)
        return try XCTUnwrap(command as? any ToolCommand).call()
    }

    // MARK: - Parsing

    func testSearch() throws {
        XCTAssertEqual(
            try call(["search", "coffee"]),
            ToolCall(tool: "maps_search", arguments: ["query": "coffee"])
        )
        XCTAssertEqual(
            try call(["search", "coffee"] + place).arguments,
            ["query": "coffee", "region": .object(placeArguments)]
        )
        XCTAssertEqual(
            try call(["search", "coffee", "--radius", "1000", "-L", "5"] + place).arguments,
            [
                "query": "coffee", "region": .object(placeArguments.merging(["radius": .double(1000)]) { $1 }),
                "limit": 5,
            ]
        )
        for arguments in [["--latitude", "1"], ["--radius", "1000"]] {
            XCTAssertThrowsError(try call(["search", "coffee"] + arguments), "\(arguments)")
        }
    }

    func testExplore() throws {
        XCTAssertEqual(
            try call(["explore", "cafe", "--radius", "500", "--limit", "3"] + place),
            ToolCall(
                tool: "maps_explore",
                arguments: placeArguments.merging(["category": "cafe", "radius": .double(500), "limit": 3]) { $1 }
            )
        )
        XCTAssertThrowsError(try call(["explore", "volcano"] + place))
        XCTAssertThrowsError(try call(["explore", "cafe"]))
    }

    func testDirections() throws {
        XCTAssertEqual(
            try call(["directions", "--origin-address", "Portland", "--destination-address", "Salem"]),
            ToolCall(
                tool: "maps_directions",
                arguments: ["originAddress": "Portland", "destinationAddress": "Salem"]
            )
        )
        XCTAssertEqual(
            try call([
                "directions", "--origin-coordinates", "-33.8, 151.2", "--destination-coordinates", "45.5,-122.6",
                "--transport-type", "walking",
            ]).arguments,
            [
                "originCoordinates": ["latitude": .double(-33.8), "longitude": .double(151.2)],
                "destinationCoordinates": .object(placeArguments), "transportType": "walking",
            ]
        )
        let destination = ["--destination-address", "Salem"]
        for origin in [
            [], ["--origin-address", "A", "--origin-coordinates", "1,2"], ["--origin-coordinates", "1"],
            ["--origin-coordinates", "91,2"], ["--origin-coordinates", "nan,2"], ["--origin-coordinates", "1,2,3"],
            ["--origin-address", "A", "--transport-type", "transit"],
        ] {
            XCTAssertThrowsError(try call(["directions"] + origin + destination), "\(origin)")
        }
    }

    func testETA() throws {
        XCTAssertEqual(
            try call([
                "eta", "--origin-latitude", "45.5", "--origin-longitude", "-122.6", "--destination-latitude", "-1",
                "--destination-longitude", "2", "--transport-type", "transit",
            ]),
            ToolCall(
                tool: "maps_eta",
                arguments: [
                    "originLatitude": .double(45.5), "originLongitude": .double(-122.6),
                    "destinationLatitude": .double(-1), "destinationLongitude": .double(2),
                    "transportType": "transit",
                ]
            )
        )
    }

    func testImage() throws {
        let size = ["--latitude-delta", "0.05", "--longitude-delta", "0.1"]
        let required = placeArguments.merging(["latitudeDelta": .double(0.05), "longitudeDelta": .double(0.1)]) { $1 }
        XCTAssertEqual(
            try call(["image", "-o", "a.png"] + place + size),
            ToolCall(tool: "maps_generate", arguments: required)
        )
        XCTAssertEqual(
            try call(
                [
                    "image", "--width", "640", "--height", "480", "--map-type", "mutedStandard",
                    "--show-points-of-interest", "--show-buildings",
                ] + place + size
            ).arguments,
            required.merging([
                "width": 640, "height": 480, "mapType": "mutedStandard", "showPointsOfInterest": true,
                "showBuildings": true,
            ]) { $1 }
        )
        XCTAssertEqual(
            try call(["image", "--point-of-interest", "cafe", "--point-of-interest", "park"] + place + size).arguments,
            required.merging(["showPointsOfInterest": ["cafe", "park"]]) { $1 }
        )
        let both = ["--show-points-of-interest", "--point-of-interest", "cafe"]
        XCTAssertThrowsError(try call(["image"] + both + place + size))
    }

    // MARK: - Text

    func testPlaceText() throws {
        let result = try JSONText(
            parsing: #"""
                [{"name":"Cafe","address":{"streetAddress":"1 Main St","addressLocality":"Portland"},
                "geo":{"latitude":45.5,"longitude":-122.6},"telephone":"+1555"},
                {"name":"Park","geo":{"latitude":1,"longitude":2}}]
                """#
        )
        let text = """
            Cafe  1 Main St, Portland  +1555  45.5,-122.6
            Park  1,2
            """
        XCTAssertEqual(MapsCommand.Search.text(for: result, style: .plain), text)
        XCTAssertEqual(MapsCommand.Explore.text(for: result, style: .plain), text)
    }

    func testDirectionsText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@type":"Trip","name":"I-5 S","tripOrigin":{"name":"Portland","geo":{"latitude":45.5,"longitude":-122.6}},
                "itinerary":[{"description":"","geo":{"latitude":1,"longitude":2}},
                {"description":"Turn left","geo":{"latitude":1,"longitude":2}},
                {"description":"Arrive","geo":{"latitude":1,"longitude":2}},{"name":"Salem"}]}
                """#
        )
        XCTAssertEqual(
            MapsCommand.Directions.text(for: result, style: .plain),
            """
            Route: I-5 S
            From: Portland  45.5,-122.6
              1. Turn left
              2. Arrive
            To: Salem
            """
        )
    }

    func testETAText() throws {
        let result = try JSONText(
            parsing: #"""
                {"@type":"Trip","arrivalTime":"2026-12-01T12:30:00Z","departureTime":"2026-12-01T12:00:00Z",
                "itinerary":[{"name":"A"}]}
                """#
        )
        XCTAssertEqual(
            MapsCommand.ETA.text(for: result, style: .plain),
            """
            Departure: \(LocalTime.text("2026-12-01T12:00:00Z"))
            Arrival: \(LocalTime.text("2026-12-01T12:30:00Z"))
            """
        )
    }
}
