import Foundation
import SmithCore

/// Keyless NYC MTA arrivals and service alerts for Subway, LIRR, and Metro-North.
public struct MTAService: Sendable {
    public struct ArrivalsOptions: Sendable {
        public var stop: String
        public var system = MTASystem.subway
        public var line: String?
        public var direction = MTADirectionFilter.all
        public var limit = 10
        public var refreshStops = false
        public var view = OutputView.summary
        public init(stop: String) { self.stop = stop }
    }

    public struct AlertsOptions: Sendable {
        public var system = MTAAlertSystem.subway
        /// Route IDs; each value may itself be a comma-separated list.
        public var lines: [String] = []
        public var activeOnly = true
        public var limit = 25
        public var wrapUntrusted = false
        public var view = OutputView.summary
        public init() {}
    }

    private struct Snapshot: Sendable {
        let feed: GTFSRTFeed
        /// Seconds since the feed was fetched when it came from the cache.
        let age: Int?
    }

    /// The platforms to report and the lines that decide which Transit Feeds to fetch.
    private struct StopTarget {
        var stopIds: Set<String>
        var lines: Set<String>
    }

    let transport: any MapsHTTPTransport
    let cache: MTACacheStore
    let now: @Sendable () -> Date

    public init(
        transport: any MapsHTTPTransport = LiveMapsHTTPTransport(),
        cacheDirectoryURL: URL = MTACacheStore.defaultDirectoryURL(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.transport = transport
        cache = MTACacheStore(directoryURL: cacheDirectoryURL)
        self.now = now
    }

    public func arrivals(_ options: ArrivalsOptions) async throws -> SmithPage<MTAArrivalsExtras, MTAArrival> {
        let stop = options.stop.trimmingCharacters(in: .whitespacesAndNewlines)
        let rail = options.system != .subway
        let directions: Set<MTADirectionFilter> = rail ? [.inbound, .outbound, .all] : [.north, .south, .all]
        guard !stop.isEmpty, (1...50).contains(options.limit) else {
            throw MapsService.usage("Supply --stop and a --limit of 1...50.")
        }
        guard directions.contains(options.direction) else {
            throw MapsService.usage("Use --direction north|south for subway and inbound|outbound for lirr or mnr.")
        }
        var line = options.line?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rail { line = line?.uppercased() }
        if let line, line.isEmpty || (!rail && !MTAFeedCatalog.isSubwayLine(line)) {
            throw MapsService.usage("Unknown subway line for --line.")
        }

        let (index, staticWarning) = try await staticIndex(options.system, refresh: options.refreshStops)
        var routes: Set<String>?
        if let line {
            routes = rail ? index?.routeIds(matching: line) ?? [line] : [line]
            if routes?.isEmpty == true { throw MapsService.usage("Unknown line for --line.") }
        }
        let target = try stopTarget(stop, system: options.system, routes: routes, index: index)
        let feeds = MTAFeedCatalog.arrivalFeeds(system: options.system, lines: routes ?? target.lines)
        let (snapshots, feedWarning) = try await snapshots(feeds)

        let moment = now()
        var arrivals: [MTAArrival] = []
        for update in snapshots.flatMap(\.feed.tripUpdates) where routes?.contains(update.routeId) != false {
            for stop in update.stops where target.stopIds.contains(stop.stopId) {
                let direction = Self.direction(of: update, at: stop.stopId, rail: rail)
                guard let time = stop.arrival ?? stop.departure, time >= moment,
                    options.direction == .all || options.direction.rawValue == direction
                else { continue }
                arrivals.append(
                    MTAArrival(
                        routeId: update.routeId, stopId: stop.stopId,
                        stopName: index?.station(of: stop.stopId).flatMap { index?.stations[$0]?.name },
                        direction: direction, arrivalTime: time,
                        minutesAway: Int((time.timeIntervalSince(moment) / 60).rounded()), tripId: update.tripId,
                        assignedTrack: stop.actualTrack ?? stop.scheduledTrack ?? stop.railTrack,
                        trainStatus: options.view == .full ? stop.trainStatus : nil))
            }
        }
        arrivals.sort { ($0.arrivalTime, $0.tripId) < ($1.arrivalTime, $1.tripId) }
        // Observed live: the Metro-North feed omits direction_id, so a direction filter there matches nothing.
        let undirected = rail && options.direction != .all && arrivals.isEmpty
            && snapshots.contains { $0.feed.tripUpdates.contains { $0.directionId == nil } }
        let directionWarning = undirected ? "This Transit Feed omits train direction; retry with --direction all." : nil
        return SmithPage(
            outcome: SmithOutcome(warnings: [staticWarning, feedWarning, directionWarning].compactMap(\.self)),
            extras: Self.extras(snapshots), results: Array(arrivals.prefix(options.limit)))
    }

    public func alerts(_ options: AlertsOptions = .init()) async throws -> SmithPage<MTAArrivalsExtras, MTAAlert> {
        guard (1...100).contains(options.limit), let feed = MTAFeedCatalog.alertFeeds[options.system] else {
            throw MapsService.usage("--limit must be 1...100.")
        }
        let wanted = Set(
            options.lines.flatMap { $0.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty })
        let (snapshots, _) = try await snapshots([feed])
        let moment = now()
        let matching = snapshots.flatMap(\.feed.alerts).filter { alert in
            let inWindow = alert.activePeriods.isEmpty || alert.activePeriods.contains {
                ($0.start ?? .distantPast) <= moment && moment < ($0.end ?? .distantFuture)
            }
            let onLine = wanted.isEmpty || alert.routeIds.contains { wanted.contains($0.uppercased()) }
            return onLine && (inWindow || !options.activeOnly)
        }
        return SmithPage(
            extras: Self.extras(snapshots),
            results: matching.prefix(options.limit).map { Self.projection($0, options: options) })
    }
}

extension MTAService {
    private static let effects = [
        1: "no_service", 2: "reduced_service", 3: "significant_delays", 4: "detour", 5: "additional_service",
        6: "modified_service", 7: "other_effect", 8: "unknown_effect", 9: "stop_moved", 10: "no_effect",
        11: "accessibility_issue"
    ]

    /// Summary views cap `description` at 240 characters. Fencing applies after truncation.
    private static func projection(_ alert: GTFSRTAlert, options: AlertsOptions) -> MTAAlert {
        let full = options.view == .full
        var description = alert.description
        var truncated: Bool?
        if !full, let text = description {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > 240 {
                description = SmithTextTruncation.truncate(trimmed, maxCharacters: 239).text
                truncated = true
            } else {
                description = trimmed
            }
        }
        func fenced(_ text: String) -> String {
            options.wrapUntrusted ? SmithContentFence.wrap(text, tag: "untrusted-transit-alert") : text
        }
        return MTAAlert(
            id: alert.id, lines: Set(alert.routeIds).sorted(), effect: alert.effect.flatMap { effects[$0] },
            header: fenced(alert.header ?? ""), description: description.map(fenced),
            descriptionTruncated: truncated,
            activePeriods: full && !alert.activePeriods.isEmpty ? alert.activePeriods : nil)
    }

    private static func extras(_ snapshots: [Snapshot]) -> MTAArrivalsExtras {
        MTAArrivalsExtras(
            feedTimestamp: snapshots.compactMap(\.feed.timestamp).min(),
            cacheAgeSeconds: snapshots.compactMap(\.age).max())
    }

    /// Subway platforms end in `N` or `S`; the NYCT extension and then `direction_id` back that up.
    private static func direction(of update: GTFSRTTripUpdate, at stopId: String, rail: Bool) -> String {
        if rail {
            return update.directionId.map { $0 == 1 ? "inbound" : "outbound" } ?? "unknown"
        }
        if stopId.count == 4, let suffix = stopId.last, suffix == "N" || suffix == "S" {
            return suffix == "N" ? "north" : "south"
        }
        if let direction = update.nyctDirection, direction == 1 || direction == 3 {
            return direction == 1 ? "north" : "south"
        }
        return update.directionId.map { $0 == 0 ? "north" : "south" } ?? "unknown"
    }

    /// Without a static index, only something shaped like a stop ID can be looked up.
    private static func looksLikeStopID(_ stop: String, rail: Bool) -> Bool {
        guard stop.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        return rail ? stop.allSatisfy(\.isNumber) : (3...4).contains(stop.count) && stop.contains(where: \.isNumber)
    }

    private func stopTarget(_ stop: String, system: MTASystem, routes: Set<String>?, index: MTAStaticIndex?)
        throws -> StopTarget {
        guard let index else {
            let identifier = system == .subway ? stop.uppercased() : stop
            guard Self.looksLikeStopID(identifier, rail: system != .subway) else {
                throw SmithError(
                    code: "mta_static_cache_unavailable",
                    message: "Station names need MTA static stop data, which could not be downloaded.",
                    exitCode: .runtimeOrUncertainFailure, retrySafe: true)
            }
            let platforms = system == .subway ? [identifier, identifier + "N", identifier + "S"] : [identifier]
            return StopTarget(stopIds: Set(platforms), lines: [])
        }
        func serves(_ station: String) -> Bool {
            routes.map { !$0.isDisjoint(with: index.stations[station]?.lines ?? []) } ?? true
        }
        let code = index.stations.first { $0.value.code?.lowercased() == stop.lowercased() }?.key
        if let exact = [stop, stop.uppercased()].first(where: { index.station(of: $0) != nil }) ?? code,
            let station = index.station(of: exact) {
            guard serves(station) else {
                throw SmithError(code: "stop_not_found", message: "No MTA stop matches --stop.", exitCode: .notFound)
            }
            let platforms = exact == station ? index.platforms(of: station) : [exact]
            return StopTarget(stopIds: platforms, lines: Set(index.stations[station]?.lines ?? []))
        }
        let complexes = Set(index.stations(named: stop).compactMap { index.stations[$0]?.complex })
            .filter { index.members(ofComplex: $0).contains(where: serves) }.sorted()
        guard let complex = complexes.first else {
            throw SmithError(code: "stop_not_found", message: "No MTA stop matches --stop.", exitCode: .notFound)
        }
        guard complexes.count == 1 else {
            throw SmithError(
                code: "ambiguous_stop", message: "Several stations match --stop. Pass --line or a stop ID.",
                exitCode: .ambiguousTarget,
                candidates: complexes.map { id in
                    SmithCandidate(
                        id: id, title: index.stations[id]?.name ?? id,
                        source: index.lines(ofComplex: id).joined(separator: ", "))
                })
        }
        let stations = index.members(ofComplex: complex).filter(serves)
        return StopTarget(
            stopIds: stations.reduce(into: []) { $0.formUnion(index.platforms(of: $1)) },
            lines: Set(index.lines(ofComplex: complex)))
    }
}

extension MTAService {
    /// The fresh cached index, else a new download, else a stale cached index with a warning, else nothing.
    /// Oversized static archives (`upstream_response_too_large`) propagate directly instead of degrading.
    private func staticIndex(_ system: MTASystem, refresh: Bool) async throws
        -> (index: MTAStaticIndex?, warning: String?) {
        let name = "\(system.rawValue).json"
        let entry = cache.read("static", name, now: now())
        let cached = entry.flatMap { try? JSONDecoder().decode(MTAStaticIndex.self, from: $0.data) }
        if !refresh, let cached, let age = entry?.age, (0...MTACacheStore.staticTTL).contains(age) {
            return (cached, nil)
        }
        do {
            guard let url = MTAFeedCatalog.staticURL(for: system) else { throw MapsTransitError.unavailable }
            let response = try await transport.get(url: url, headers: [:], timeout: .seconds(20), maxBytes: 16 << 20)
            guard response.statusCode == 200 else { throw MapsTransitError.status(response.statusCode) }
            let index = try MTAStaticIndex.build(archive: response.body)
            if let data = try? JSONEncoder().encode(index) {
                try? cache.write(data, folder: "static", name: name, now: now())
            }
            return (index, nil)
        } catch {
            if (error as? SmithError)?.code == "upstream_response_too_large" { throw error }
            guard let cached else { return (nil, "MTA static stop data is unavailable, so stop names are omitted.") }
            return (cached, "MTA static stop data could not be refreshed, so cached stop data was used.")
        }
    }

    private func snapshot(_ feed: String) async throws -> Snapshot {
        let name = feed.replacingOccurrences(of: "%2F", with: "-") + ".pb"
        if let entry = cache.read("feeds", name, now: now()), (0...MTACacheStore.feedTTL).contains(entry.age),
            let decoded = try? GTFSRTWireReader.decode(entry.data) {
            return Snapshot(feed: decoded, age: Int(entry.age))
        }
        guard let url = MTAFeedCatalog.realtimeURL(feed) else { throw MapsTransitError.unavailable }
        let response = try await transport.get(url: url, headers: [:], timeout: .seconds(10), maxBytes: 4 << 20)
        guard response.statusCode == 200 else { throw MapsTransitError.status(response.statusCode) }
        let decoded = try GTFSRTWireReader.decode(response.body)
        try? cache.write(response.body, folder: "feeds", name: name, now: now())
        return Snapshot(feed: decoded, age: nil)
    }

    /// Fetches `feeds` at most four at a time. Fails only when every feed fails.
    private func snapshots(_ feeds: [String]) async throws -> (snapshots: [Snapshot], warning: String?) {
        var pending = feeds.makeIterator()
        var loaded: [Snapshot] = []
        var failure: (any Error)?
        await withTaskGroup(of: Result<Snapshot, any Error>.self) { group in
            func start(_ feed: String) {
                group.addTask {
                    do { return .success(try await snapshot(feed)) } catch { return .failure(error) }
                }
            }
            for _ in 0..<4 { pending.next().map(start) }
            for await result in group {
                switch result {
                case .success(let snapshot): loaded.append(snapshot)
                case .failure(let error): failure = failure ?? error
                }
                pending.next().map(start)
            }
        }
        if let failure, loaded.isEmpty { throw failure }
        return (loaded, failure == nil ? nil : "Some MTA Transit Feeds were unavailable, so results may be incomplete.")
    }
}
