@testable import CobbleMaps
import CoreGraphics
import Foundation

actor FakeMapKitBackend: MapKitBackend {
    let item = ResolvedMapItem(id: "sample-id", name: "Sample Cafe", coordinate: .init(lat: 42, lon: -72),
                               shortAddress: "12 Sample St", fullAddress: "12 Sample St, Example City",
                               cityName: "Example City", cityWithContext: nil, regionName: nil, regionCode: nil,
                               category: "cafe", phone: nil, url: nil, timeZone: nil, alternateIds: nil)
    private(set) var calls: [String] = []
    let sceneAvailable: Bool

    init(sceneAvailable: Bool = true) { self.sceneAvailable = sceneAvailable }

    func search(query: String, near: MapCoordinate?, radiusMeters: Double,
                category: String?, limit: Int) -> [ResolvedMapItem] {
        calls.append("search \(query)")
        return [item]
    }

    func place(identifier: String) throws -> ResolvedMapItem {
        calls.append("place \(identifier)")
        guard identifier == item.id else { throw MapKitErrorTranslator.placeMissing }
        return item
    }

    func geocode(address: String, limit: Int) -> [ResolvedMapItem] {
        calls.append("geocode \(address)")
        return []
    }

    func reverseGeocode(coordinate: MapCoordinate, limit: Int) -> [ResolvedMapItem] { [item] }

    // swiftlint:disable:next function_parameter_count
    func directions(origin: ResolvedMapItem, destination: ResolvedMapItem, mode: MapTransportMode,
                    alternatives: Bool, departureDate: Date?, arrivalDate: Date?) -> [MapDirectionsResult] {
        [.init(mode: mode, origin: origin.endpoint, destination: destination.endpoint, name: "Sample route",
               distanceMeters: 10, expectedTravelSeconds: 15, advisoryNotices: nil,
               steps: [.init(instruction: "Turn left", distanceMeters: 10, notice: nil, transportType: "walk")])]
    }

    func eta(origin: ResolvedMapItem, destination: ResolvedMapItem, mode: MapTransportMode,
             departureDate: Date?, arrivalDate: Date?) -> MapETA {
        .init(mode: mode, origin: origin.endpoint, destination: destination.endpoint, distanceMeters: 10,
              expectedTravelSeconds: 15, expectedDepartureDate: departureDate, expectedArrivalDate: arrivalDate)
    }

    // swiftlint:disable:next function_parameter_count
    func renderSnapshot(center: MapCoordinate, spanMeters: Double, width: Int, height: Int,
                        scale: Int, style: MapSnapshotStyle) throws -> RenderedMapImage {
        calls.append("snapshot")
        return try image(center, width * scale, height * scale)
    }

    func renderLookAround(coordinate: MapCoordinate, width: Int, height: Int) throws -> RenderedMapImage {
        calls.append("look-around")
        guard sceneAvailable else { throw MapKitErrorTranslator.sceneMissing }
        return try image(coordinate, width, height)
    }

    private func image(_ center: MapCoordinate, _ width: Int, _ height: Int) throws -> RenderedMapImage {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let image = context.makeImage() else { throw MapKitErrorTranslator.renderFailed }
        return RenderedMapImage(cgImage: image, widthPx: width, heightPx: height, coordinate: center)
    }
}
