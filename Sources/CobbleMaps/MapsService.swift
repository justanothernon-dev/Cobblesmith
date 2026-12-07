import Foundation
import SmithCore

public struct MapImageOptions: Sendable {
    public var out: String
    public var width = 800
    public var height = 600
    public var format = MapImageFormat.jpeg
    public var overwrite = false

    public init(out: String) { self.out = out }

    func validate() throws {
        guard (128...2048).contains(width), (128...2048).contains(height) else {
            throw MapsService.usage("Image width and height must be 128...2048.")
        }
    }
}

public struct MapRouteOptions: Sendable {
    public var mode: MapTransportMode
    public var departureDate: Date?
    public var arrivalDate: Date?
    public init(mode: MapTransportMode) { self.mode = mode }
}

public struct MapLocationResolver: Sendable {
    let backend: any MapKitBackend

    public init(backend: any MapKitBackend = LiveMapKitBackend()) { self.backend = backend }

    public func resolve(_ raw: String, flagName: String) async throws -> ResolvedMapItem {
        switch try MapLocationSpec.parse(raw, flagName: flagName) {
        case .coordinate(let coordinate):
            return ResolvedMapItem(
                id: nil, name: nil, coordinate: coordinate, shortAddress: nil, fullAddress: nil,
                cityName: nil, cityWithContext: nil, regionName: nil, regionCode: nil,
                category: nil, phone: nil, url: nil, timeZone: nil, alternateIds: nil)
        case .placeID(let identifier):
            return try await backend.place(identifier: identifier)
        case .query(let query):
            do {
                if let first = try await backend.geocode(address: query, limit: 1).first { return first }
            } catch let error as SmithError where error.code == "place_not_found" {
                // A named place can match local search even when postal geocoding finds nothing.
            }
            guard
                let first = try await backend.search(
                    query: query, near: nil, radiusMeters: 5000,
                    category: nil, limit: 1
                ).first
            else {
                throw MapKitErrorTranslator.placeMissing
            }
            return first
        }
    }
}

public struct MapsService: Sendable {
    let backend: any MapKitBackend
    let resolver: MapLocationResolver
    let publisher: MapsImagePublisher

    public init(
        backend: any MapKitBackend = LiveMapKitBackend(), homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()
    ) {
        self.backend = backend
        resolver = MapLocationResolver(backend: backend)
        publisher = MapsImagePublisher(home: homeDirectoryURL)
    }

    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    static func requireSingleTime(_ departure: Date?, _ arrival: Date?) throws {
        guard departure == nil || arrival == nil else {
            throw usage("Choose either --depart-at or --arrive-by.")
        }
    }

    public struct SearchOptions: Sendable {
        public var near: String?
        public var radius: Double?
        public var category: String?
        public var limit = 10
        public var view = OutputView.summary
        public init() {}
    }

    public func search(_ query: String, options: SearchOptions = .init()) async throws -> [MapPlace] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            (1...25).contains(options.limit)
        else { throw Self.usage("Supply a query and a limit of 1...25.") }
        if let radius = options.radius, options.near == nil || !(100...100000).contains(radius) {
            throw Self.usage("--radius requires --near and must be 100...100000 meters.")
        }
        if let category = options.category, LiveMapKitBackend.categories[category] == nil {
            throw Self.usage("Unknown place category.")
        }
        var near: MapCoordinate?
        if let raw = options.near { near = try await resolver.resolve(raw, flagName: "--near").coordinate }
        let items = try await backend.search(
            query: query, near: near, radiusMeters: options.radius ?? 5000,
            category: options.category, limit: options.limit)
        return try places(items, view: options.view, near: near)
    }

    public func place(_ raw: String, view: OutputView = .full) async throws -> MapPlace {
        let item = try await backend.place(identifier: MapLocationSpec.identifier(raw))
        return projection(item, view: view, near: nil)
    }

    public func geocode(_ address: String, limit: Int = 5, view: OutputView = .summary) async throws -> [MapPlace] {
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.usage("Enter an address.")
        }
        try checkGeocodeLimit(limit)
        return try await places(backend.geocode(address: address, limit: limit), view: view)
    }

    public func reverseGeocode(_ raw: String, limit: Int = 5, view: OutputView = .summary) async throws
        -> [MapPlace] {
        try checkGeocodeLimit(limit)
        guard case .coordinate(let coordinate) = try MapLocationSpec.parse(raw, flagName: "coordinate") else {
            throw MapLocationSpec.invalid("coordinate")
        }
        return try await places(backend.reverseGeocode(coordinate: coordinate, limit: limit), view: view)
    }

    private func checkGeocodeLimit(_ limit: Int) throws {
        guard (1...10).contains(limit) else { throw Self.usage("--limit must be 1...10.") }
    }

    private func places(_ items: [ResolvedMapItem], view: OutputView, near: MapCoordinate? = nil) throws
        -> [MapPlace] {
        guard !items.isEmpty else { throw MapKitErrorTranslator.placeMissing }
        return items.map { projection($0, view: view, near: near) }
    }

    private func projection(_ item: ResolvedMapItem, view: OutputView, near: MapCoordinate?) -> MapPlace {
        let full = view == .full
        return MapPlace(
            id: item.id, name: item.name, coordinate: item.coordinate, shortAddress: item.shortAddress,
            cityWithContext: item.cityWithContext, category: item.category,
            distanceMeters: near.map { Int($0.location.distance(from: item.coordinate.location).rounded()) },
            fullAddress: full ? item.fullAddress : nil, cityName: full ? item.cityName : nil,
            regionName: full ? item.regionName : nil, regionCode: full ? item.regionCode : nil,
            phone: full ? item.phone : nil, url: full ? item.url : nil, timeZone: full ? item.timeZone : nil,
            alternateIds: full ? item.alternateIds : nil
        )
    }
}

extension MapsService {
    private func endpoints(_ origin: String, _ destination: String, options: MapRouteOptions) async throws
        -> (ResolvedMapItem, ResolvedMapItem) {
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        return try await (
            resolver.resolve(origin, flagName: "--origin"),
            resolver.resolve(destination, flagName: "--destination")
        )
    }

    public func directions(
        origin: String, destination: String, options: MapRouteOptions = .init(mode: .walk),
        alternatives: Bool = false, view: OutputView = .summary
    ) async throws -> [MapDirectionsResult] {
        guard options.mode != .transit else {
            throw SmithError(
                code: "transit_steps_unavailable", message: "Use cobble maps eta --mode transit for travel time.",
                exitCode: .usageError)
        }
        let (start, end) = try await endpoints(origin, destination, options: options)
        let routes = try await backend.directions(
            origin: start, destination: end, mode: options.mode,
            alternatives: alternatives, departureDate: options.departureDate,
            arrivalDate: options.arrivalDate)
        guard !routes.isEmpty else { throw MapKitErrorTranslator.routeMissing }
        guard view == .summary else { return routes }
        return routes.map { route in
            MapDirectionsResult(
                mode: route.mode, origin: route.origin, destination: route.destination, name: route.name,
                distanceMeters: route.distanceMeters, expectedTravelSeconds: route.expectedTravelSeconds,
                advisoryNotices: route.advisoryNotices,
                steps: route.steps.map {
                    MapRouteStep(
                        instruction: $0.instruction, distanceMeters: $0.distanceMeters, notice: $0.notice,
                        transportType: nil)
                })
        }
    }

    public func eta(origin: String, destination: String, options: MapRouteOptions = .init(mode: .transit))
        async throws -> MapETA {
        let (start, end) = try await endpoints(origin, destination, options: options)
        return try await backend.eta(
            origin: start, destination: end, mode: options.mode,
            departureDate: options.departureDate, arrivalDate: options.arrivalDate)
    }

    public func snapshot(
        center: String, options: MapImageOptions, spanMeters: Double = 800,
        scale: Int = 2, style: MapSnapshotStyle = .standard
    ) async throws -> MapImageReceipt {
        try options.validate()
        guard (100...500000).contains(spanMeters), (1...2).contains(scale) else {
            throw Self.usage("Snapshot span must be 100...500000 meters and scale must be 1 or 2.")
        }
        return try await publisher.publish(options: options, span: spanMeters, style: style) {
            let point = try await resolver.resolve(center, flagName: "--center").coordinate
            return try await backend.renderSnapshot(
                center: point, spanMeters: spanMeters, width: options.width,
                height: options.height, scale: scale, style: style)
        }
    }

    public func lookAround(at location: String, options: MapImageOptions) async throws -> MapImageReceipt {
        try options.validate()
        return try await publisher.publish(options: options) {
            let point = try await resolver.resolve(location, flagName: "--at").coordinate
            return try await backend.renderLookAround(
                coordinate: point, width: options.width, height: options.height)
        }
    }
}
