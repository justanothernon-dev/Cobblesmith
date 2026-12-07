import Foundation
import SmithCore

public struct HTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

/// The one seam through which `CobbleMaps` reaches the network, so tests run without live upstream calls.
public protocol MapsHTTPTransport: Sendable {
    func get(url: URL, headers: [String: String], timeout: Duration, maxBytes: Int) async throws -> HTTPResponse
    func post(url: URL, headers: [String: String], body: Data, timeout: Duration, maxBytes: Int) async throws
        -> HTTPResponse
}

public enum MTASystem: String, Codable, Sendable, Equatable, CaseIterable {
    case subway, lirr, mnr
}

public enum MTAAlertSystem: String, Codable, Sendable, Equatable, CaseIterable {
    case subway, lirr, mnr, all
}

public enum MTADirectionFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case north, south, inbound, outbound, all
}

public struct MTAArrivalsExtras: SmithDomainOutcomeExtras, Codable {
    public let feedTimestamp: Date?
    public let cacheAgeSeconds: Int?
}

public struct MTAArrival: Codable, Sendable, Equatable {
    public let routeId: String
    public let stopId: String
    public let stopName: String?
    public let direction: String
    public let arrivalTime: Date
    public let minutesAway: Int
    public let tripId: String
    public let assignedTrack: String?
    public let trainStatus: String?  // rail full view
}

public struct MTAAlertPeriod: Codable, Sendable, Equatable {
    public let start: Date?
    public let end: Date?
}

public struct MTAAlert: Codable, Sendable, Equatable {
    public let id: String
    public let lines: [String]
    public let effect: String?
    public let header: String
    public let description: String?
    public let descriptionTruncated: Bool?
    public let activePeriods: [MTAAlertPeriod]?  // full view only
}

public struct TransitExtras: SmithDomainOutcomeExtras, Codable {
    public let provider: String  // "google_routes_v2"
}

public struct TransitLeg: Codable, Sendable, Equatable {
    public let mode: String  // "walk" | "subway" | "bus" | "train" | "light_rail" | "rail"
    public let distanceMeters: Int?
    public let durationSeconds: Int?
    public let instruction: String?
    public let line: String?
    public let headsign: String?
    public let agency: String?
    public let departureStop: String?
    public let arrivalStop: String?
    public let departureTime: Date?
    public let arrivalTime: Date?
    public let stopCount: Int?
}

public struct TransitItinerary: Codable, Sendable, Equatable {
    public let origin: MapResolvedEndpoint
    public let destination: MapResolvedEndpoint
    public let durationSeconds: Int
    public let distanceMeters: Int
    public let departureTime: Date?
    public let arrivalTime: Date?
    public let legs: [TransitLeg]
}

public enum TransitRoutingPreference: String, Sendable, Equatable, CaseIterable {
    case lessWalking = "less-walking"
    case fewerTransfers = "fewer-transfers"
}

/// Fixed-message errors shared by the MTA and Google Routes adapters. No message carries upstream text.
enum MapsTransitError {
    static let timeout = failure("maps_timeout", "The transit service exceeded the request deadline.", retry: true)
    static let unavailable = failure("maps_unavailable", "The transit service could not complete the request.")
    static let malformed = failure("maps_unavailable", "The transit service returned an unreadable response.")
    static let throttled = failure("maps_throttled", "The transit service is throttling requests.", retry: true)
    static let tooLarge = failure(
        "upstream_response_too_large", "The transit service response exceeded its size limit.", retry: false)
    static let endpointRefused = failure(
        "maps_unavailable", "The request URL is outside the Maps endpoint allowlist.", retry: false)

    private static func failure(_ code: String, _ message: String, retry: Bool = true) -> SmithError {
        SmithError(code: code, message: message, exitCode: .runtimeOrUncertainFailure, retrySafe: retry)
    }

    /// The error for a keyless upstream status that is not `200`.
    static func status(_ statusCode: Int) -> SmithError { statusCode == 429 ? throttled : unavailable }
}
