@testable import CobbleMaps
import CoreGraphics
import Foundation
import ObjectiveC
import Testing

actor FakeMapKitBackend: MapKitBackend {
    struct TransitCall: Sendable {
        let origin: MapResolvedEndpoint
        let destination: MapResolvedEndpoint
        let departureDate: Date?
        let arrivalDate: Date?
        let maximumRoutes: Int
    }

    static func target(id: String?, name: String?, lat: Double = 42) -> MapResolvedTarget {
        MapResolvedTarget(place: MapPlace(
            id: id, name: name, coordinate: .init(lat: lat, lon: -72), shortAddress: "12 Sample St",
            cityWithContext: nil, category: "cafe", distanceMeters: nil, mapsUrl: nil,
            fullAddress: "12 Sample St, Example City",
            cityName: "Example City", regionName: nil, regionCode: nil, phone: nil, url: nil,
            timeZone: nil, alternateIds: nil))
    }

    let item = target(id: "sample-id", name: "Sample Cafe")
    private let candidates: [MapResolvedTarget]?
    private let boards: [Double: StationBoardSnapshot]
    private(set) var calls: [String] = []
    private(set) var searches: [String] = []
    private let scripted: [String: [MapResolvedTarget]]?
    private(set) var transitCall: TransitCall?
    private(set) var searchNear: MapCoordinate?
    private(set) var searchRadius: Double?
    private(set) var searchLimit: Int?
    let sceneAvailable: Bool
    private let routeCount: Int

    init(sceneAvailable: Bool = true, candidates: [MapResolvedTarget]? = nil,
         boards: [Double: StationBoardSnapshot] = [:], routeCount: Int = 1,
         scripted: [String: [MapResolvedTarget]]? = nil) {
        self.scripted = scripted
        self.sceneAvailable = sceneAvailable
        self.candidates = candidates
        self.boards = boards
        self.routeCount = routeCount
    }

    func search(query: String, near: MapCoordinate?, radiusMeters: Double, limit: Int, transitOnly: Bool)
        -> [MapResolvedTarget] {
        calls.append("search \(query)")
        let key = transitOnly ? "transit:\(query)" : query
        searches.append(key)
        searchNear = near
        searchRadius = radiusMeters
        searchLimit = limit
        if let scripted { return scripted[key] ?? [] }
        return candidates ?? [item]
    }

    func place(identifier: String) throws -> MapResolvedTarget {
        calls.append("place \(identifier)")
        guard let result = (candidates ?? [item]).first(where: { $0.place.id == identifier }) else {
            throw MapKitErrorTranslator.placeMissing
        }
        return result
    }

    func geocode(address: String, limit: Int) -> [MapResolvedTarget] {
        calls.append("geocode \(address)")
        return []
    }

    func stationBoard(target: MapResolvedTarget) -> StationBoardSnapshot {
        calls.append("board \(target.place.id ?? "")")
        return boards[target.place.coordinate.lat] ?? .init(
            hasTransitInfo: false, lines: [], systems: [], departures: [], incidents: [])
    }

    func transit(origin: MapResolvedTarget, destination: MapResolvedTarget, departureDate: Date?,
                 arrivalDate: Date?, maximumRoutes: Int) -> [TransitItinerary] {
        transitCall = .init(origin: origin.place.endpoint, destination: destination.place.endpoint,
                            departureDate: departureDate, arrivalDate: arrivalDate, maximumRoutes: maximumRoutes)
        let itinerary = TransitItinerary(
            origin: origin.place.endpoint, destination: destination.place.endpoint, durationSeconds: 60,
            distanceMeters: 100, departureTime: departureDate, arrivalTime: arrivalDate, fareText: "1.50",
            legs: [], mapsUrl: "")
        return Array(repeating: itinerary, count: routeCount)
    }

    func directions(origin: MapResolvedTarget, destination: MapResolvedTarget, mode: MapTransportMode,
                    departureDate: Date?, arrivalDate: Date?) -> [MapRoute] {
        let route = MapRoute(name: "Sample route", distanceMeters: 10, durationSeconds: 15, advisoryNotices: nil,
                             steps: [.init(instruction: "Turn left", distanceMeters: 10, notice: nil)])
        return Array(repeating: route, count: routeCount)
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
        return RenderedMapImage(cgImage: image, coordinate: center)
    }
}

// Give synthetic transit payloads their native superclass and serve literal field values.
final class TransitPayloadFixture: NSObject {
    private let fields: NSDictionary
    private final class Key: NSObject, @unchecked Sendable {}
    private static let storage = Key()

    init(_ fields: [String: Any]) { self.fields = fields as NSDictionary }

    private static var storageKey: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(storage).toOpaque())
    }

    private static func field(_ receiver: AnyObject, _ selector: Selector) -> AnyObject? {
        let fixture = objc_getAssociatedObject(receiver, storageKey) as? TransitPayloadFixture
        let value = fixture?.fields[NSStringFromSelector(selector)]
        return value is NSNull ? nil : value as AnyObject?
    }

    func object(subclassOf className: String) throws -> NSObject {
        let superclass: AnyClass = try #require(NSClassFromString(className))
        let allocated: AnyClass? = objc_allocateClassPair(superclass, "TestRoute_" + UUID().uuidString, 0)
        let type: AnyClass = try #require(allocated)
        // Match the scalar ABI at each getter, including unsigned route durations and identifiers.
        let objectValue: @convention(c) (AnyObject, Selector) -> AnyObject? = { TransitPayloadFixture.field($0, $1) }
        let distance: @convention(c) (AnyObject, Selector) -> Double = {
            (TransitPayloadFixture.field($0, $1) as? NSNumber)?.doubleValue ?? 0
        }
        let seconds: @convention(c) (AnyObject, Selector) -> UInt32 = {
            (TransitPayloadFixture.field($0, $1) as? NSNumber)?.uint32Value ?? 0
        }
        let count: @convention(c) (AnyObject, Selector) -> UInt64 = {
            (TransitPayloadFixture.field($0, $1) as? NSNumber)?.uint64Value ?? 0
        }
        let status: @convention(c) (AnyObject, Selector) -> Int64 = {
            (TransitPayloadFixture.field($0, $1) as? NSNumber)?.int64Value ?? 0
        }
        let flag: @convention(c) (AnyObject, Selector) -> Bool = {
            (TransitPayloadFixture.field($0, $1) as? NSNumber)?.boolValue ?? false
        }
        for name in fields.allKeys.compactMap({ $0 as? String }) {
            let getter: (IMP, String) = switch name {
            case "distance": (unsafeBitCast(distance, to: IMP.self), "d@:")
            case "duration", "expectedTime": (unsafeBitCast(seconds, to: IMP.self), "I@:")
            case "muid", "numberOfTransitStops": (unsafeBitCast(count, to: IMP.self), "Q@:")
            case "liveStatus": (unsafeBitCast(status, to: IMP.self), "q@:")
            case "isCanceled", "isBlockingIncident": (unsafeBitCast(flag, to: IMP.self), "B@:")
            default: (unsafeBitCast(objectValue, to: IMP.self), "@@:")
            }
            let added = class_addMethod(type, NSSelectorFromString(name), getter.0, getter.1)
            try #require(added)
        }
        objc_registerClassPair(type)
        let node = try #require(class_createInstance(type, 0) as? NSObject)
        objc_setAssociatedObject(node, Self.storageKey, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return node
    }
}
