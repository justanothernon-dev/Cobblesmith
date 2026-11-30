// Haversine distance adapted from photos-macos-mcp's GeoUtils (MIT).
import Foundation
import GrannyCore

struct PhotosGeoFilter {
    private static let earthRadiusKm = 6_371.0
    private let latitude: Double
    private let longitude: Double
    private let radius: Double

    init?(near: String?, radiusKm: Double?) throws {
        if near == nil, radiusKm == nil { return nil }
        let components = near?.split(separator: ",", omittingEmptySubsequences: false)
            .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let components, components.count == 2,
              (-90...90).contains(components[0]), (-180...180).contains(components[1]),
              let radiusKm, radiusKm.isFinite, radiusKm > 0 else {
            throw GrannyError(code: "invalid_query", message: "Use --near lat,lon with a positive --radius-km.",
                              exitCode: .usageError)
        }
        latitude = components[0]
        longitude = components[1]
        radius = radiusKm / Self.earthRadiusKm
    }

    var bounds: (sql: String, values: [String]) {
        let latitudeDelta = radius * 180 / .pi
        let south = max(-90, latitude - latitudeDelta)
        let north = min(90, latitude + latitudeDelta)
        var sql = "(a.ZLATITUDE BETWEEN ? AND ? AND a.ZLONGITUDE > -180 AND a.ZLONGITUDE <= 180"
        var values = [String(south), String(north)]
        if south > -90, north < 90 {
            let longitudeDelta = asin(min(1, sin(radius) / cos(latitude * .pi / 180))) * 180 / .pi
            let west = longitude - longitudeDelta
            let east = longitude + longitudeDelta
            if west <= -180 || east > 180 {
                sql += " AND (a.ZLONGITUDE >= ? OR a.ZLONGITUDE <= ?)"
                values += [String(west <= -180 ? west + 360 : west), String(east > 180 ? east - 360 : east)]
            } else {
                sql += " AND a.ZLONGITUDE BETWEEN ? AND ?"
                values += [String(west), String(east)]
            }
        }
        return (sql + ")", values)
    }

    func contains(_ coordinate: PhotoCoordinate?) -> Bool {
        guard let coordinate else { return false }
        let lat = latitude * .pi / 180
        let otherLat = coordinate.latitude * .pi / 180
        let halfLongitude = (coordinate.longitude - longitude) * .pi / 360
        let haversine = pow(sin((otherLat - lat) / 2), 2)
            + cos(lat) * cos(otherLat) * pow(sin(halfLongitude), 2)
        return 2 * asin(sqrt(min(1, max(0, haversine)))) <= radius
    }
}
