import Foundation
import SmithCore

/// Opt-in door-to-door Transit Itineraries from Google Routes API v2, limited to Essentials-SKU fields.
/// The API key comes only from the caller's environment and never appears in any output or error.
public struct GoogleRoutesService: Sendable {
    public static let apiKeyVariable = "GOOGLE_ROUTES_API_KEY"
    /// Essentials-SKU fields only. A field outside this list can move the request to a higher-priced SKU.
    public static let fieldMask = [
        "routes.duration", "routes.distanceMeters", "routes.legs.duration", "routes.legs.distanceMeters",
        "routes.legs.steps.travelMode", "routes.legs.steps.distanceMeters", "routes.legs.steps.staticDuration",
        "routes.legs.steps.navigationInstruction", "routes.legs.steps.transitDetails",
        "routes.legs.steps.localizedValues"
    ].joined(separator: ",")
    static let transitModes = ["bus", "subway", "train", "light_rail", "rail"]

    public struct Options: Sendable {
        public var origin: String
        public var destination: String
        public var departureDate: Date?
        public var arrivalDate: Date?
        /// Comma-separated subset of `bus,subway,train,light_rail,rail`.
        public var modes: String?
        public var preference: TransitRoutingPreference?
        public var alternatives = false
        public init(origin: String, destination: String) {
            self.origin = origin
            self.destination = destination
        }
    }

    let transport: any MapsHTTPTransport
    let resolver: MapLocationResolver
    let environment: [String: String]

    public init(
        transport: any MapsHTTPTransport = LiveMapsHTTPTransport(),
        resolver: MapLocationResolver = MapLocationResolver(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.transport = transport
        self.resolver = resolver
        self.environment = environment
    }

    public func transit(_ options: Options) async throws -> SmithPage<TransitExtras, TransitItinerary> {
        let key = environment[Self.apiKeyVariable]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            throw SmithError(
                code: "missing_api_key", message: "Set \(Self.apiKeyVariable) in the calling environment.",
                exitCode: .permissionOrGuardBlocked)
        }
        try MapsService.requireSingleTime(options.departureDate, options.arrivalDate)
        let modes = (options.modes ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard modes.allSatisfy(Self.transitModes.contains), options.modes == nil || !modes.isEmpty else {
            throw MapsService.usage("--modes accepts bus, subway, train, light_rail, and rail.")
        }
        let origin = try await resolver.resolve(options.origin, flagName: "--origin").endpoint
        let destination = try await resolver.resolve(options.destination, flagName: "--destination").endpoint
        guard let url = URL(string: MapsEndpointAllowlist.googleComputeRoutes) else {
            throw MapsTransitError.unavailable
        }
        let body = try JSONSerialization.data(
            withJSONObject: Self.requestBody(origin.coordinate, destination.coordinate, modes: modes, options: options),
            options: [.sortedKeys])
        let response = try await transport.post(
            url: url,
            headers: [
                "Content-Type": "application/json", "X-Goog-Api-Key": key, "X-Goog-FieldMask": Self.fieldMask
            ],
            body: body, timeout: .seconds(15), maxBytes: 2 << 20)
        let routes = try Self.routes(from: response)
        return SmithPage(
            extras: TransitExtras(provider: "google_routes_v2"),
            results: try routes.map { try $0.itinerary(origin: origin, destination: destination) })
    }

    static func requestBody(
        _ origin: MapCoordinate, _ destination: MapCoordinate, modes: [String], options: Options
    ) -> [String: Any] {
        func waypoint(_ point: MapCoordinate) -> [String: Any] {
            ["location": ["latLng": ["latitude": point.lat, "longitude": point.lon]]]
        }
        var body: [String: Any] = [
            "origin": waypoint(origin), "destination": waypoint(destination), "travelMode": "TRANSIT"
        ]
        if let date = options.departureDate { body["departureTime"] = date.formatted(.iso8601) }
        if let date = options.arrivalDate { body["arrivalTime"] = date.formatted(.iso8601) }
        if options.alternatives { body["computeAlternativeRoutes"] = true }
        var preferences: [String: Any] = [:]
        if !modes.isEmpty { preferences["allowedTravelModes"] = modes.map { $0.uppercased() } }
        if let preference = options.preference {
            preferences["routingPreference"] = preference == .lessWalking ? "LESS_WALKING" : "FEWER_TRANSFERS"
        }
        if !preferences.isEmpty { body["transitPreferences"] = preferences }
        return body
    }

    private static let badRequestMessages: [String: String] = [
        "INVALID_ARGUMENT": "Google Routes rejected the request (INVALID_ARGUMENT).",
        "FAILED_PRECONDITION": "Google Routes rejected the request (FAILED_PRECONDITION).",
        "OUT_OF_RANGE": "Google Routes rejected the request (OUT_OF_RANGE).",
        "UNIMPLEMENTED": "Google Routes rejected the request (UNIMPLEMENTED)."
    ]

    /// Maps the HTTP status to a fixed message. The response body is never echoed; a `400` maps only known
    /// Google RPC status names to hardcoded messages.
    private static func routes(from response: HTTPResponse) throws -> [GoogleRoute] {
        switch response.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(GoogleRoutesResponse.self, from: response.body) else {
                throw MapsTransitError.malformed
            }
            guard let routes = decoded.routes, !routes.isEmpty else { throw MapKitErrorTranslator.routeMissing }
            return routes
        case 400:
            let status = (try? JSONDecoder().decode(GoogleRoutesFailure.self, from: response.body))?.error?.status
            throw MapsService.usage(status.flatMap { badRequestMessages[$0] } ?? "Google Routes rejected the request.")
        case 401, 403:
            throw SmithError(
                code: "google_routes_auth_failed",
                message: "Google Routes refused the API key. Check the key, its API restrictions, and billing.",
                exitCode: .permissionOrGuardBlocked)
        case 429: throw MapsTransitError.throttled
        default: throw MapsTransitError.unavailable
        }
    }
}

private struct GoogleRoutesFailure: Decodable {
    struct Detail: Decodable { let status: String? }
    let error: Detail?
}

private struct GoogleRoutesResponse: Decodable {
    let routes: [GoogleRoute]?
}

private struct GoogleRoute: Decodable {
    struct Leg: Decodable { let steps: [Step]? }
    struct Named: Decodable { let name: String? }
    struct Vehicle: Decodable { let type: String? }
    struct Instruction: Decodable { let instructions: String? }
    struct Line: Decodable {
        let name: String?
        let nameShort: String?
        let agencies: [Named]?
        let vehicle: Vehicle?
    }
    struct Stops: Decodable {
        let arrivalStop: Named?
        let departureStop: Named?
        let arrivalTime: String?
        let departureTime: String?
    }
    struct Transit: Decodable {
        let stopDetails: Stops?
        let headsign: String?
        let transitLine: Line?
        let stopCount: Int?
    }
    struct Step: Decodable {
        let travelMode: String?
        let distanceMeters: Int?
        let staticDuration: String?
        let navigationInstruction: Instruction?
        let transitDetails: Transit?
    }

    let duration: String?
    let distanceMeters: Int?
    let legs: [Leg]?

    private static let maxDurationSeconds = 365 * 24 * 60 * 60

    private static func parseSeconds(_ raw: String?) throws -> Int? {
        guard let raw else { return nil }
        let number = raw.dropLast()
        // Google durations are plain decimals ("1920s", "1.5s"); refuse exponents, signs, and words.
        guard raw.hasSuffix("s"), !number.isEmpty, number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
            let value = Double(number),
            value.isFinite, value >= 0, value <= Double(maxDurationSeconds)
        else { throw MapsTransitError.malformed }
        return Int(value.rounded())
    }

    private static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date(raw, strategy: .iso8601))
            ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    private static func mode(_ step: Step) -> String {
        guard step.travelMode == "TRANSIT" else { return "walk" }
        switch step.transitDetails?.transitLine?.vehicle?.type {
        case "SUBWAY": return "subway"
        case "BUS": return "bus"
        case "HEAVY_RAIL", "COMMUTER_TRAIN": return "train"
        case "LIGHT_RAIL", "TRAM": return "light_rail"
        default: return "rail"
        }
    }

    /// One Transit Leg per Google step. The itinerary's times extend the first and last transit steps by
    /// the walking that precedes and follows them.
    func itinerary(origin: MapResolvedEndpoint, destination: MapResolvedEndpoint) throws -> TransitItinerary {
        let steps = (legs ?? []).flatMap { $0.steps ?? [] }
        let stepDurations = try steps.map { try Self.parseSeconds($0.staticDuration) }
        let routeDuration = try Self.parseSeconds(duration) ?? 0
        let transit = steps.indices.filter { steps[$0].travelMode == "TRANSIT" }
        func walking(_ range: some Sequence<Int>) throws -> TimeInterval {
            var total = 0
            for index in range {
                guard let seconds = stepDurations[index] else { continue }
                let (sum, overflow) = total.addingReportingOverflow(seconds)
                guard !overflow, sum <= Self.maxDurationSeconds else { throw MapsTransitError.malformed }
                total = sum
            }
            return TimeInterval(total)
        }
        let departure = try transit.first.flatMap { first in
            let leadWalk = try walking(steps.indices.prefix(upTo: first))
            return Self.date(steps[first].transitDetails?.stopDetails?.departureTime)?.addingTimeInterval(-leadWalk)
        }
        let arrival = try transit.last.flatMap { last in
            let trailWalk = try walking(steps.indices.suffix(from: last + 1))
            return Self.date(steps[last].transitDetails?.stopDetails?.arrivalTime)?.addingTimeInterval(trailWalk)
        }
        let mapped = zip(steps, stepDurations).map { step, stepSeconds in
            let details = step.transitDetails
            return TransitLeg(
                mode: Self.mode(step), distanceMeters: step.distanceMeters,
                durationSeconds: stepSeconds,
                instruction: step.navigationInstruction?.instructions,
                line: details?.transitLine?.nameShort ?? details?.transitLine?.name, headsign: details?.headsign,
                agency: details?.transitLine?.agencies?.first?.name,
                departureStop: details?.stopDetails?.departureStop?.name,
                arrivalStop: details?.stopDetails?.arrivalStop?.name,
                departureTime: Self.date(details?.stopDetails?.departureTime),
                arrivalTime: Self.date(details?.stopDetails?.arrivalTime), stopCount: details?.stopCount)
        }
        return TransitItinerary(
            origin: origin, destination: destination, durationSeconds: routeDuration,
            distanceMeters: distanceMeters ?? 0, departureTime: departure, arrivalTime: arrival, legs: mapped)
    }
}
