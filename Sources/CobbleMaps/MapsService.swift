import Foundation
import SmithCore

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
                    query: query, near: nil, radiusMeters: 5000, limit: 1, transitOnly: false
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
    private let temporaryDirectory: URL
    private let now: @Sendable () -> Date

    public init(
        backend: any MapKitBackend = LiveMapKitBackend(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        temporaryDirectory: URL = MapsService.environmentTemporaryDirectory,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.backend = backend
        resolver = MapLocationResolver(backend: backend)
        publisher = MapsImagePublisher(home: homeDirectoryURL)
        self.temporaryDirectory = temporaryDirectory
        self.now = now
    }

    public static var environmentTemporaryDirectory: URL {
        let path = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 }
        return URL(fileURLWithPath: path ?? NSTemporaryDirectory(), isDirectory: true)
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
        public var radiusMiles: Double?
        public var limit = 10
        public init() {}
    }

    private static let metersPerMile = 1609.344
    private static let defaultRadiusMiles = 3.0

    public func search(_ query: String, options: SearchOptions = .init()) async throws -> [MapPlace] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            (1...25).contains(options.limit)
        else { throw Self.usage("Supply a query and a limit of 1...25.") }
        if let radius = options.radiusMiles, options.near == nil || !(0.1...100).contains(radius) {
            throw Self.usage("--radius requires --near and must be 0.1...100 miles.")
        }
        let near = try await searchCenter(options.near)
        let items = try await backend.search(
            query: query, near: near,
            radiusMeters: (options.radiusMiles ?? Self.defaultRadiusMiles) * Self.metersPerMile,
            limit: options.limit, transitOnly: false)
        guard !items.isEmpty else { throw MapKitErrorTranslator.placeMissing }
        return items.map { $0.place.searchItem(near: near) }
    }

    public func get(_ raw: String) async throws -> MapPlace {
        try await backend.place(identifier: MapLocationSpec.identifier(raw)).place.detailItem
    }

    private func searchCenter(_ raw: String?) async throws -> MapCoordinate? {
        guard let raw else { return nil }
        return try await resolver.resolve(raw, flagName: "--near").place.coordinate
    }
}

extension MapsService {
    private static let maximumRoutes = 3

    private func endpoints(_ origin: String, _ destination: String) async throws
        -> (MapResolvedTarget, MapResolvedTarget) {
        try await (
            resolver.resolve(origin, flagName: "--origin"),
            resolver.resolve(destination, flagName: "--destination")
        )
    }

    /// Walking, driving, and cycling routes. Transit goes through `transit`.
    public func directions(origin: String, destination: String, options: MapRouteOptions) async throws
        -> [MapDirectionsResult] {
        guard options.mode != .transit else { throw Self.usage("Transit routes come from transit itineraries.") }
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        let requestNow = now()
        let (start, end) = try await endpoints(origin, destination)
        let routes = try await backend.directions(
            origin: start, destination: end, mode: options.mode,
            departureDate: options.departureDate, arrivalDate: options.arrivalDate)
        guard !routes.isEmpty else { throw MapKitErrorTranslator.routeMissing }
        let link = MapsURL.directions(from: start.place.coordinate, to: end.place.coordinate, mode: options.mode)
        return routes.prefix(Self.maximumRoutes).map { route in
            // MKRoute reports only a duration, so the clock times follow from the requested end of the journey.
            let seconds = TimeInterval(route.durationSeconds)
            let departure = options.departureDate
                ?? options.arrivalDate?.addingTimeInterval(-seconds) ?? requestNow
            return MapDirectionsResult(
                mode: options.mode, origin: start.place.endpoint, destination: end.place.endpoint,
                name: route.name, distanceMeters: route.distanceMeters, durationSeconds: route.durationSeconds,
                departureTime: departure, arrivalTime: departure.addingTimeInterval(seconds),
                advisoryNotices: route.advisoryNotices, steps: route.steps, mapsUrl: link)
        }
    }

    public func transit(origin: String, destination: String, options: MapRouteOptions = .init(mode: .transit))
        async throws -> [TransitItinerary] {
        try Self.requireSingleTime(options.departureDate, options.arrivalDate)
        let (start, end) = try await endpoints(origin, destination)
        let routes = try await backend.transit(
            origin: start, destination: end, departureDate: options.departureDate,
            arrivalDate: options.arrivalDate, maximumRoutes: Self.maximumRoutes)
        guard !routes.isEmpty else { throw MapKitErrorTranslator.routeMissing }
        return Array(routes.prefix(Self.maximumRoutes))
    }

    /// Writes an 800x600 Look Around JPEG, to a new temporary file unless `out` names one.
    public func lookAround(at location: String, out: String? = nil, overwrite: Bool = false) async throws
        -> MapImageReceipt {
        let path = try out ?? temporaryImagePath()
        return try await publisher.publish(out: path, overwrite: overwrite) {
            let point = try await resolver.resolve(location, flagName: "--at").place.coordinate
            return try await backend.renderLookAround(coordinate: point, width: 800, height: 600)
        }
    }

    private func temporaryImagePath() throws -> String {
        let folder = temporaryDirectory.appendingPathComponent("cobble-maps", isDirectory: true)
        let stamp = now().formatted(.iso8601.year().month().day().dateSeparator(.omitted)
            .time(includingFractionalSeconds: true).timeSeparator(.omitted).timeZone(separator: .omitted))
        let path = folder.appendingPathComponent("look-around-\(stamp).jpg").path
        // A protected TMPDIR has to fail before anything is created inside it.
        _ = try publisher.validatedDestination(path)
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw SmithPublishErrorPolicy.standard.publishFailed("Could not create the temporary image directory.")
        }
        return path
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
        // Public transport first: a fuzzy name such as "<name>-42 St" otherwise matches street addresses.
        var attempts = [(query: name, transitOnly: true)]
        if !name.lowercased().hasSuffix("station") { attempts.append(("\(name) station", false)) }
        attempts.append((name, false))
        var candidates: [StationCandidate] = []
        for attempt in attempts {
            // Stop at the first station serving several lines. A bus or single-line stop widens to the next search.
            if candidates.contains(where: { $0.board.lines.count > 1 }) { break }
            // The unfiltered name search is only a last resort for finding any station at all.
            if !candidates.isEmpty && attempt.query == name { break }
            let known = Set(candidates.compactMap(\.place.id))
            candidates += try await stationCandidates(attempt, near: near, line: options.line)
                .filter { $0.place.id.map { !known.contains($0) } ?? true }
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

    private typealias StationCandidate = (place: MapPlace, board: StationBoardSnapshot)

    private func stationCandidates(
        _ attempt: (query: String, transitOnly: Bool), near: MapCoordinate?, line: String?
    ) async throws -> [StationCandidate] {
        let targets: [MapResolvedTarget]
        do {
            targets = try await backend.search(
                query: attempt.query, near: near, radiusMeters: 5000, limit: 8, transitOnly: attempt.transitOnly)
        } catch let error as SmithError where error.code == MapKitErrorTranslator.placeMissing.code {
            return []
        }
        var seen: Set<String> = []
        var candidates: [StationCandidate] = []
        for target in targets {
            if let id = target.place.id, !seen.insert(id).inserted { continue }
            let board = try await backend.stationBoard(target: target)
            guard board.hasTransitInfo else { continue }
            if let line, !board.lines.contains(where: { Self.matchesLine($0, filter: line) }) { continue }
            candidates.append((target.place, board))
        }
        return candidates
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
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func fenced(_ text: String) -> String {
            options.wrapUntrusted ? SmithContentFence.wrap(text, tag: "untrusted-transit-alert") : text
        }
        let clipped = incident.fullDescription.map {
            SmithTextTruncation.truncate(trimmed($0), maxCharacters: 240)
        }
        return TransitIncident(
            title: fenced(trimmed(incident.title)), summary: incident.summary.map { fenced(trimmed($0)) },
            description: clipped.map { fenced($0.text) }, descriptionTruncated: clipped?.truncated == true ? true : nil,
            isBlocking: incident.isBlocking ? true : nil)
    }
}
