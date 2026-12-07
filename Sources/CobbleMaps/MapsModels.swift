import CoreGraphics
import Foundation
import SmithCore

public struct MapCoordinate: Codable, Sendable, Equatable {
    public let lat: Double
    public let lon: Double
}

public enum MapLocationSpec: Sendable, Equatable {
    case coordinate(MapCoordinate)
    case placeID(String)
    case query(String)

    public static func parse(_ raw: String, flagName: String) throws -> MapLocationSpec {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw invalid(flagName) }
        if value.hasPrefix("place:") { return .placeID(try identifier(value)) }
        let parts = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        // A postal query can end in a numeric postcode. The latitude starts a coordinate pair.
        if parts.count > 1 && (Double(parts[0]) != nil || parts[0].isEmpty) {
            guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
                (-90...90).contains(lat), (-180...180).contains(lon)
            else { throw invalid(flagName) }
            return .coordinate(MapCoordinate(lat: lat, lon: lon))
        }
        return .query(value)
    }

    static func identifier(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = text.hasPrefix("place:") ? String(text.dropFirst(6)) : text
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid("Place ID") }
        return value
    }

    static func invalid(_ flag: String) -> SmithError {
        SmithError(code: "invalid_location", message: "Invalid location for \(flag).", exitCode: .usageError)
    }
}

public struct MapResolvedEndpoint: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
}

public struct ResolvedMapItem: Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
    public let shortAddress: String?
    public let fullAddress: String?
    public let cityName: String?
    public let cityWithContext: String?
    public let regionName: String?
    public let regionCode: String?
    public let category: String?
    public let phone: String?
    public let url: String?
    public let timeZone: String?
    public let alternateIds: [String]?

    var endpoint: MapResolvedEndpoint { .init(id: id, name: name, coordinate: coordinate) }
}

public struct MapPlace: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
    public let shortAddress: String?
    public let cityWithContext: String?
    public let category: String?
    public let distanceMeters: Int?
    // Full view only (nil in summary):
    public let fullAddress: String?
    public let cityName: String?
    public let regionName: String?
    public let regionCode: String?
    public let phone: String?
    public let url: String?
    public let timeZone: String?
    public let alternateIds: [String]?
}

public enum MapTransportMode: String, Codable, Sendable, Equatable, CaseIterable {
    case walk, drive, cycle, transit
}

public enum MapSnapshotStyle: String, Codable, Sendable, Equatable, CaseIterable {
    case standard, hybrid, imagery
}

public enum MapImageFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case jpeg, png
}

public struct RenderedMapImage: Sendable {
    public let cgImage: CGImage
    public let widthPx: Int
    public let heightPx: Int
    public let coordinate: MapCoordinate
}

public struct MapRouteStep: Codable, Sendable, Equatable {
    public let instruction: String
    public let distanceMeters: Int
    public let notice: String?
    public let transportType: String?  // full view only
}

public struct MapDirectionsResult: Codable, Sendable, Equatable {
    public let mode: MapTransportMode
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let name: String?
    public let distanceMeters: Int
    public let expectedTravelSeconds: Int
    public let advisoryNotices: [String]?
    public let steps: [MapRouteStep]
}

public struct MapETA: Codable, Sendable, Equatable {
    public let mode: MapTransportMode
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let distanceMeters: Int
    public let expectedTravelSeconds: Int
    public let expectedDepartureDate: Date?
    public let expectedArrivalDate: Date?
}

public struct MapImageReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: MapImageFormat
    public let widthPx: Int
    public let heightPx: Int
    public let bytes: Int
    public let center: MapCoordinate
    public let spanMeters: Double?  // snapshot only
    public let style: MapSnapshotStyle?  // snapshot only
}
