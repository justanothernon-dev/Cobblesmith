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

    public func resolve(_ raw: String, flagName: String) async throws -> MapResolvedTarget {
        switch try MapLocationSpec.parse(raw, flagName: flagName) {
        case .coordinate(let coordinate):
            return MapResolvedTarget(place: MapPlace(coordinate: coordinate))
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
    private let now: @Sendable () -> Date

    public init(
        backend: any MapKitBackend = LiveMapKitBackend(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.backend = backend
        resolver = MapLocationResolver(backend: backend)
        publisher = MapsImagePublisher(home: homeDirectoryURL)
        self.now = now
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
        let near = try await searchCenter(options.near)
        let items = try await backend.search(
            query: query, near: near, radiusMeters: options.radius ?? 5000,
            category: options.category, limit: options.limit)
        return try places(items, view: options.view, near: near)
    }

    public func place(_ raw: String, view: OutputView = .full) async throws -> MapPlace {
        let item = try await backend.place(identifier: MapLocationSpec.identifier(raw))
        return item.place.projected(view: view)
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

    private func searchCenter(_ raw: String?) async throws -> MapCoordinate? {
        guard let raw else { return nil }
        return try await resolver.resolve(raw, flagName: "--near").place.coordinate
    }

    private func places(_ items: [MapResolvedTarget], view: OutputView, near: MapCoordinate? = nil) throws
        -> [MapPlace] {
        guard !items.isEmpty else { throw MapKitErrorTranslator.placeMissing }
        return items.map { $0.place.projected(view: view, near: near) }
    }
}

extension MapsService {
    private func endpoints(_ origin: String, _ destination: String) async throws
        -> (MapResolvedTarget, MapResolvedTarget) {
        try await (
            resolver.resolve(origin, flagName: "--origin"),
            resolver.resolve(destination, flagName: "--destination")
        )
    }

    public func directions(
        origin: String, destination: String, options: MapRouteOptions = .init(mode: .walk),
        alternatives: Bool = false, view: OutputView = .summary
    ) async throws -> [MapDirectionsResult] {
        guard options.mode != .transit else {
            throw MapKitErrorTranslator.transitStepsUnavailable
        }
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        let (start, end) = try await endpoints(origin, destination)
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
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        let (start, end) = try await endpoints(origin, destination)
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
            let point = try await resolver.resolve(center, flagName: "--center").place.coordinate
            return try await backend.renderSnapshot(
                center: point, spanMeters: spanMeters, width: options.width,
                height: options.height, scale: scale, style: style)
        }
    }

    public func lookAround(at location: String, options: MapImageOptions) async throws -> MapImageReceipt {
        try options.validate()
        return try await publisher.publish(options: options) {
            let point = try await resolver.resolve(location, flagName: "--at").place.coordinate
            return try await backend.renderLookAround(
                coordinate: point, width: options.width, height: options.height)
        }
    }
}

extension MapsService {
    public struct DeparturesOptions: Sendable {
        public var station: String
        public var near: String?
        public var line: String?
        public var direction: String?
        public var limit = 10
        public var wrapUntrusted = false
        public var view = OutputView.summary

        public init(station: String) { self.station = station }
    }

    public func departures(_ options: DeparturesOptions) async throws
        -> SmithPage<TransitDeparturesExtras, TransitDeparture> {
        guard (1...50).contains(options.limit) else { throw Self.usage("--limit must be 1...50.") }
        let requestNow = now()
        let station = try await stationBoard(options)
        let board = station.board
        let results = board.departures.filter { departure in
            departure.departureDate >= requestNow
                && Self.matchesLine(departure.line, filter: options.line)
                && Self.matchesDirection(departure, filter: options.direction)
        }.sorted { lhs, rhs in
            (lhs.departureDate, lhs.line, lhs.headsign ?? "") < (rhs.departureDate, rhs.line, rhs.headsign ?? "")
        }.prefix(options.limit).map { departure in
            let minutesAway = Int((departure.departureDate.timeIntervalSince(requestNow) / 60).rounded())
            return TransitDeparture(
                line: departure.line, system: departure.system, direction: departure.direction,
                headsign: departure.headsign, departureTime: departure.departureDate,
                scheduledDepartureTime: departure.scheduledDepartureDate,
                minutesAway: max(0, minutesAway), liveStatus: departure.liveStatus)
        }
        let incidents = board.incidents.filter { incident in
            (incident.startDate.map { $0 <= requestNow } ?? true)
                && (incident.endDate.map { requestNow < $0 } ?? true)
                && (incident.affectedLines.isEmpty
                    || incident.affectedLines.contains { Self.matchesLine($0, filter: options.line) })
        }.sorted { lhs, rhs in
            if lhs.isBlocking != rhs.isBlocking { return lhs.isBlocking }
            guard let start = lhs.startDate else { return false }
            return rhs.startDate.map { start > $0 } ?? true
        }.prefix(25).map { Self.incident($0, options: options) }
        return SmithPage(
            extras: TransitDeparturesExtras(
                station: station.place.endpoint, lines: board.lines, systems: board.systems,
                incidents: incidents.isEmpty ? nil : incidents,
                otherStations: station.otherStations),
            results: results)
    }

    private struct SelectedStation {
        let place: MapPlace
        let board: StationBoardSnapshot
        let otherStations: [TransitStationCandidate]?
    }

    private func stationBoard(_ options: DeparturesOptions) async throws -> SelectedStation {
        switch try MapLocationSpec.parse(options.station, flagName: "--station") {
        case .coordinate:
            throw Self.usage("--station requires a station name or place:<id>.")
        case .placeID(let id):
            let target = try await backend.place(identifier: id)
            let board = try await backend.stationBoard(target: target)
            guard board.hasTransitInfo else { throw MapKitErrorTranslator.stationMissing }
            return SelectedStation(place: target.place, board: board, otherStations: nil)
        case .query(let name):
            return try await searchStation(name, options: options)
        }
    }

    private func searchStation(_ name: String, options: DeparturesOptions) async throws -> SelectedStation {
        let near = try await searchCenter(options.near)
        let targets: [MapResolvedTarget]
        do {
            targets = try await backend.search(query: name, near: near, radiusMeters: 5000, category: nil, limit: 8)
        } catch let error as SmithError where error.code == MapKitErrorTranslator.placeMissing.code {
            throw MapKitErrorTranslator.stationMissing
        }
        var candidates: [(place: MapPlace, board: StationBoardSnapshot)] = []
        for target in targets {
            let board = try await backend.stationBoard(target: target)
            guard board.hasTransitInfo else { continue }
            if let line = options.line, !board.lines.contains(where: { Self.matchesLine($0, filter: line) }) {
                continue
            }
            candidates.append((target.place, board))
        }
        let exact = candidates.firstIndex { $0.place.name?.caseInsensitiveCompare(name) == .orderedSame }
        let primary = exact ?? candidates.indices.max {
            (candidates[$0].board.lines.count, -$0) < (candidates[$1].board.lines.count, -$1)
        }
        guard let primary else { throw MapKitErrorTranslator.stationMissing }
        let otherStations: [TransitStationCandidate] = candidates.enumerated().compactMap { index, candidate in
            guard index != primary, let id = candidate.place.id,
                !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return TransitStationCandidate(id: id, name: candidate.place.name, lines: candidate.board.lines)
        }
        return SelectedStation(
            place: candidates[primary].place, board: candidates[primary].board,
            otherStations: otherStations.isEmpty ? nil : otherStations)
    }

    private static func matchesLine(_ line: String, filter: String?) -> Bool {
        filter.map { line.caseInsensitiveCompare($0) == .orderedSame } ?? true
    }

    private static func matchesDirection(_ departure: StationBoardSnapshot.RawDeparture, filter: String?) -> Bool {
        guard let filter else { return true }
        return departure.direction?.range(of: filter, options: .caseInsensitive) != nil
            || departure.headsign?.range(of: filter, options: .caseInsensitive) != nil
    }

    private static func incident(_ incident: StationBoardSnapshot.RawIncident, options: DeparturesOptions)
        -> TransitIncident {
        let full = options.view == .full
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func fenced(_ text: String) -> String {
            options.wrapUntrusted ? SmithContentFence.wrap(text, tag: "untrusted-transit-alert") : text
        }
        var description = incident.fullDescription.map(trimmed)
        var truncated: Bool?
        if !full, let text = description {
            let clipped = SmithTextTruncation.truncate(text, maxCharacters: 240)
            description = clipped.text
            truncated = clipped.truncated ? true : nil
        }
        return TransitIncident(
            title: fenced(trimmed(incident.title)), summary: incident.summary.map { fenced(trimmed($0)) },
            description: description.map(fenced), descriptionTruncated: truncated,
            startDate: full ? incident.startDate : nil, endDate: full ? incident.endDate : nil,
            isBlocking: incident.isBlocking ? true : nil, affectedLines: full ? incident.affectedLines : nil)
    }
}

extension MapsService {
    public struct TransitOptions: Sendable {
        public var origin: String
        public var destination: String
        public var departureDate: Date?
        public var arrivalDate: Date?
        public var modes: String?
        public var preference: TransitRoutingPreference?
        public var alternatives = false

        public init(origin: String, destination: String) {
            self.origin = origin
            self.destination = destination
        }
    }

    public func transit(_ options: TransitOptions) async throws -> SmithPage<EmptyOutcomeExtras, TransitItinerary> {
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        let avoided = try Self.avoidedModes(options.modes)
        let (origin, destination) = try await endpoints(options.origin, options.destination)
        let routes = try await backend.transit(
            origin: origin, destination: destination, departureDate: options.departureDate,
            arrivalDate: options.arrivalDate, avoidedModes: avoided, preference: options.preference,
            alternatives: options.alternatives)
        guard !routes.isEmpty else { throw MapKitErrorTranslator.routeMissing }
        return SmithPage(results: routes)
    }

    private static func avoidedModes(_ modes: String?) throws -> [TransitAllowedMode] {
        guard let modes else { return [] }
        let allowed = try Set(modes.split(separator: ",", omittingEmptySubsequences: false).map { token in
            let name = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let mode = TransitAllowedMode(rawValue: name) else {
                throw usage("--modes accepts bus, subway, rail, light_rail, and ferry.")
            }
            return mode
        })
        return TransitAllowedMode.allCases.filter { !allowed.contains($0) }
    }
}
