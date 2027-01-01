import CoreLocation
import JSONSchema
import MapKit

/// The limits that the tools enforce, which their schemas also give.
enum MapLimits {
    static let latitude = -90.0 ... 90
    static let longitude = -180.0 ... 180
    static let latitudeDelta = 0.0 ... 180
    static let longitudeDelta = 0.0 ... 360
    /// The largest search radius in meters, about half of the way around the Earth.
    static let radius = 20_000_000.0
}

extension JSONSchema {
    static let latitude = degrees(in: MapLimits.latitude)
    static let longitude = degrees(in: MapLimits.longitude)

    static func degrees(in range: ClosedRange<Double>, description: String? = nil) -> JSONSchema {
        .number(description: description, minimum: range.lowerBound, maximum: range.upperBound)
    }

    static func coordinates(description: String) -> JSONSchema {
        .object(
            description: description,
            properties: ["latitude": latitude, "longitude": longitude],
            required: ["latitude", "longitude"],
            additionalProperties: false
        )
    }

    static func searchRadius(default defaultRadius: Double) -> JSONSchema {
        .number(
            description: "Search radius in meters",
            default: .double(defaultRadius),
            maximum: MapLimits.radius,
            exclusiveMinimum: 0
        )
    }
}

/// Reads the coordinates of a tool call, and the sizes that go with them.
///
/// MapKit raises an Objective-C exception, which ends the app,
/// for a snapshot or a points-of-interest request that isn't on the map,
/// so these methods check every value before MapKit sees it.
extension [String: Value] {
    func requiredNumber(_ name: String, in range: ClosedRange<Double>) throws -> Double {
        guard let number = try number(name, in: range) else {
            throw ArgumentError.invalid("\(name) is required")
        }
        return number
    }

    func coordinate(
        latitude: String = "latitude",
        longitude: String = "longitude"
    ) throws -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: try requiredNumber(latitude, in: MapLimits.latitude),
            longitude: try requiredNumber(longitude, in: MapLimits.longitude)
        )
    }

    /// The coordinate in an object argument, or `nil` when the argument is absent or null.
    func coordinate(inObject name: String) throws -> CLLocationCoordinate2D? {
        try object(name) { try $0.coordinate() }
    }

    /// The result of reading an object argument, or `nil` when the argument is absent or null.
    ///
    /// An error in the object names the whole path, such as `region.latitude`.
    func object<T>(_ name: String, _ read: (Self) throws -> T) throws -> T? {
        guard let value = self[name], !value.isNull else { return nil }
        guard let object = value.objectValue else {
            throw ArgumentError.invalid("\(name) has the wrong type")
        }
        do {
            return try read(object)
        } catch ArgumentError.invalid(let message) {
            throw ArgumentError.invalid("\(name).\(message)")
        }
    }

    /// A search radius in meters.
    func radius(default defaultRadius: Double) throws -> Double {
        let radius = try number("radius") ?? defaultRadius
        guard radius > 0, radius.isFinite else {
            throw ArgumentError.invalid("radius must be more than 0")
        }
        guard radius <= MapLimits.radius else {
            throw ArgumentError.invalid("radius must be at most \(MapLimits.radius.argumentText)")
        }
        return radius
    }

    /// The number of places that a search returns, which is at least one.
    func resultLimit(default defaultLimit: Int) -> Int {
        Swift.max(self["limit"]?.intValue ?? defaultLimit, 1)
    }

    /// The region that a search prefers.
    ///
    /// Meridians meet at the poles, so the longitude span that MapKit derives from a distance
    /// grows without limit there. A region that reaches a pole covers every longitude instead.
    func searchRegion(default defaultRadius: Double) throws -> MKCoordinateRegion {
        let center = try coordinate()
        let radius = try radius(default: defaultRadius)
        var region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: radius,
            longitudinalMeters: radius
        )
        region.span.latitudeDelta = Swift.min(region.span.latitudeDelta, 180)
        if abs(center.latitude) + region.span.latitudeDelta / 2 >= 90 {
            region.span.longitudeDelta = 360
        }
        return region
    }

    /// The region of a map image.
    func mapRegion() throws -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: try coordinate(),
            span: MKCoordinateSpan(
                latitudeDelta: try requiredNumber("latitudeDelta", in: MapLimits.latitudeDelta),
                longitudeDelta: try requiredNumber("longitudeDelta", in: MapLimits.longitudeDelta)
            )
        )
    }

    /// The size of a map image.
    func mapSize(default defaultSize: CGSize) throws -> CGSize {
        let width = try integer("width") ?? Int(defaultSize.width)
        let height = try integer("height") ?? Int(defaultSize.height)
        guard width > 0, height > 0 else {
            throw ArgumentError.invalid("width and height must be more than 0")
        }
        return CGSize(width: width, height: height)
    }
}
