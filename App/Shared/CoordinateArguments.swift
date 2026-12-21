import CoreLocation
import MapKit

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
            latitude: try requiredNumber(latitude, in: -90 ... 90),
            longitude: try requiredNumber(longitude, in: -180 ... 180)
        )
    }

    /// The coordinate in an object argument, or `nil` when the argument is absent or null.
    func coordinate(inObject name: String) throws -> CLLocationCoordinate2D? {
        guard let value = self[name], !value.isNull else { return nil }
        guard let object = value.objectValue else {
            throw ArgumentError.invalid("\(name) has the wrong type")
        }
        return try object.coordinate()
    }

    /// A search radius in meters.
    func radius(default defaultRadius: Double) throws -> Double {
        let radius = try number("radius") ?? defaultRadius
        guard radius > 0, radius.isFinite else {
            throw ArgumentError.invalid("radius must be more than 0")
        }
        return radius
    }

    /// The region of a map image.
    func mapRegion() throws -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: try coordinate(),
            span: MKCoordinateSpan(
                latitudeDelta: try requiredNumber("latitudeDelta", in: 0 ... 180),
                longitudeDelta: try requiredNumber("longitudeDelta", in: 0 ... 360)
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
