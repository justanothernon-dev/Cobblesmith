import CGeoServices
import CoreGraphics
import Foundation
import MapKit
import SmithCore

public struct MapCoordinate: Codable, Sendable, Equatable {
    public let lat: Double
    public let lon: Double

    var location: CLLocation { CLLocation(latitude: lat, longitude: lon) }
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
        let value = (text.hasPrefix("place:") ? String(text.dropFirst(6)) : text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw invalid("Place ID") }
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

final class NativeMapItemBox: @unchecked Sendable {
    @MainActor let item: MKMapItem

    @MainActor init(_ item: MKMapItem) {
        self.item = item
    }
}

public struct MapResolvedTarget: Sendable {
    public let place: MapPlace
    let nativeBox: NativeMapItemBox?

    init(place: MapPlace, nativeBox: NativeMapItemBox? = nil) {
        self.place = place
        self.nativeBox = nativeBox
    }
}

public struct MapPlace: Codable, Sendable, Equatable {
    public let id: String?
    public let name: String?
    public let coordinate: MapCoordinate
    public let shortAddress: String?
    public let cityWithContext: String?
    public let category: String?
    public let distanceMeters: Int?
    public let mapsUrl: String?
    // `maps get` only:
    public let fullAddress: String?
    public let cityName: String?
    public let regionName: String?
    public let regionCode: String?
    public let phone: String?
    public let url: String?
    public let timeZone: String?
    public let alternateIds: [String]?
}

extension MapPlace {
    init(coordinate: MapCoordinate) {
        self.init(
            id: nil, name: nil, coordinate: coordinate, shortAddress: nil, cityWithContext: nil,
            category: nil, distanceMeters: nil, mapsUrl: nil, fullAddress: nil, cityName: nil, regionName: nil,
            regionCode: nil, phone: nil, url: nil, timeZone: nil, alternateIds: nil)
    }

    var endpoint: MapResolvedEndpoint { .init(id: id, name: name, coordinate: coordinate) }

    /// The compact shape `maps search` returns for each match.
    func searchItem(near: MapCoordinate?) -> MapPlace {
        MapPlace(
            id: id, name: name, coordinate: coordinate, shortAddress: shortAddress,
            cityWithContext: cityWithContext, category: category,
            distanceMeters: near.map { Int($0.location.distance(from: coordinate.location).rounded()) },
            mapsUrl: MapsURL.place(id: id, name: name, coordinate: coordinate),
            fullAddress: nil, cityName: nil, regionName: nil, regionCode: nil,
            phone: nil, url: nil, timeZone: nil, alternateIds: nil)
    }

    /// The `maps get` shape. The address parts are dropped when the two full lines already carry them.
    var detailItem: MapPlace {
        let complete = fullAddress != nil && cityWithContext != nil
        return MapPlace(
            id: id, name: name, coordinate: coordinate, shortAddress: complete ? nil : shortAddress,
            cityWithContext: cityWithContext, category: category, distanceMeters: nil,
            mapsUrl: MapsURL.place(id: id, name: name, coordinate: coordinate),
            fullAddress: fullAddress, cityName: complete ? nil : cityName,
            regionName: complete ? nil : regionName, regionCode: complete ? nil : regionCode,
            phone: phone, url: url, timeZone: timeZone, alternateIds: alternateIds)
    }

    /// Turns an Apple point-of-interest raw value such as `MKPOICategoryPublicTransport` into `public-transport`.
    static func category(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let prefix = "MKPOICategory"
        let name = raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
        return name
            .replacing(/([a-z0-9])([A-Z])/) { "\($0.1)-\($0.2)" }
            .replacing(/([A-Z]+)([A-Z][a-z])/) { "\($0.1)-\($0.2)" }
            .lowercased()
    }
}

enum MapsURL {
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static func pair(_ coordinate: MapCoordinate) -> String { "\(coordinate.lat),\(coordinate.lon)" }

    static func place(id: String?, name: String?, coordinate: MapCoordinate) -> String {
        if let id, !id.isEmpty { return "https://maps.apple.com/place?place-id=\(encode(id))" }
        let query = name.map { "&q=\(encode($0))" } ?? ""
        return "https://maps.apple.com/?ll=\(pair(coordinate))\(query)"
    }

    /// Links the resolved coordinates, so Apple Maps opens the same endpoints that were routed.
    static func directions(from origin: MapCoordinate, to destination: MapCoordinate, mode: MapTransportMode)
        -> String {
        let flag = switch mode {
        case .transit: "r"
        case .walk: "w"
        case .drive: "d"
        case .cycle: "c"
        }
        return "https://maps.apple.com/?saddr=\(pair(origin))&daddr=\(pair(destination))&dirflg=\(flag)"
    }
}

public enum MapTransportMode: String, Codable, Sendable, Equatable, CaseIterable {
    case walk, drive, cycle, transit

    var transport: MKDirectionsTransportType {
        switch self {
        case .walk: .walking
        case .drive: .automobile
        case .cycle: .cycling
        case .transit: .transit
        }
    }
}

public struct RenderedMapImage: Sendable {
    public let cgImage: CGImage
    public let coordinate: MapCoordinate
}

public struct MapRouteStep: Codable, Sendable, Equatable {
    public let instruction: String
    public let distanceMeters: Int
    public let notice: String?
}

/// One route as `MKDirections` reports it, before timing and links are attached.
public struct MapRoute: Sendable, Equatable {
    public let name: String?
    public let distanceMeters: Int
    public let durationSeconds: Int
    public let advisoryNotices: [String]?
    public let steps: [MapRouteStep]
}

public struct MapDirectionsResult: Codable, Sendable, Equatable {
    public let mode: MapTransportMode
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let name: String?
    public let distanceMeters: Int
    public let durationSeconds: Int
    public let departureTime: Date
    public let arrivalTime: Date
    public let advisoryNotices: [String]?
    public let steps: [MapRouteStep]
    public let mapsUrl: String
}

public struct MapImageReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let bytes: Int
    public let center: MapCoordinate
}

extension StationBoardSnapshot {
    init(dto: CGSStationBoardDTO) {
        self.init(
            hasTransitInfo: dto.hasTransitInfo, lines: dto.lines, systems: dto.systems,
            departures: dto.departures.map {
                .init(
                    line: $0.line, system: $0.system, direction: $0.direction, headsign: $0.headsign,
                    departureDate: $0.departureDate, scheduledDepartureDate: $0.scheduledDepartureDate,
                    liveStatus: $0.liveStatus)
            },
            incidents: dto.incidents.map {
                .init(
                    title: $0.title, summary: $0.summary, fullDescription: $0.fullDescription,
                    startDate: $0.startDate, endDate: $0.endDate, isBlocking: $0.isBlocking,
                    affectedLines: $0.affectedLines)
            })
    }
}

extension TransitItinerary {
    init(dto: CGSTransitRouteDTO, origin: MapResolvedEndpoint, destination: MapResolvedEndpoint) {
        self.init(
            origin: origin, destination: destination,
            durationSeconds: dto.durationSeconds, distanceMeters: dto.distanceMeters,
            departureTime: dto.departureTime, arrivalTime: dto.arrivalTime, fareText: dto.fareText,
            legs: dto.legs.map { TransitLeg(dto: $0) },
            mapsUrl: MapsURL.directions(from: origin.coordinate, to: destination.coordinate, mode: .transit))
    }
}

private extension TransitLeg {
    init(dto: CGSTransitLegDTO) {
        self.init(
            mode: dto.mode, distanceMeters: dto.distanceMeters?.intValue,
            durationSeconds: dto.durationSeconds?.intValue, instruction: dto.instruction,
            line: dto.line, headsign: dto.headsign, agency: dto.agency,
            departureStop: dto.departureStop, arrivalStop: dto.arrivalStop, departureTime: dto.departureTime,
            arrivalTime: dto.arrivalTime, stopCount: dto.stopCount?.intValue)
    }
}
