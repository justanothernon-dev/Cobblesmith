import Foundation
import SmithCore

public struct TransitStationCandidate: Codable, Sendable, Equatable {
    public let id: String
    public let name: String?
    public let lines: [String]
}

public struct TransitIncident: Codable, Sendable, Equatable {
    public let title: String
    public let summary: String?
    public let description: String?
    public let descriptionTruncated: Bool?
    public let isBlocking: Bool?
}

public struct TransitDeparturesExtras: SmithDomainOutcomeExtras, Codable, Sendable, Equatable {
    public let station: MapResolvedEndpoint
    public let lines: [String]
    public let systems: [String]
    public let incidents: [TransitIncident]?
    public let otherStations: [TransitStationCandidate]?
}

public struct TransitDeparture: Codable, Sendable, Equatable {
    public let line: String
    public let system: String?
    public let direction: String?
    public let headsign: String?
    public let departureTime: Date
    public let scheduledDepartureTime: Date?
    public let minutesAway: Int
    public let liveStatus: String  // "on_time" | "delayed" | "scheduled" | "canceled"
}

public struct StationBoardSnapshot: Sendable, Equatable {
    public let hasTransitInfo: Bool
    public let lines: [String]
    public let systems: [String]
    public let departures: [RawDeparture]
    public let incidents: [RawIncident]

    public struct RawDeparture: Sendable, Equatable {
        public let line: String
        public let system: String?
        public let direction: String?
        public let headsign: String?
        public let departureDate: Date
        public let scheduledDepartureDate: Date?
        public let liveStatus: String
    }

    public struct RawIncident: Sendable, Equatable {
        public let title: String
        public let summary: String?
        public let fullDescription: String?
        public let startDate: Date?
        public let endDate: Date?
        public let isBlocking: Bool
        public let affectedLines: [String]
    }
}

public struct TransitLeg: Codable, Sendable, Equatable {
    public let mode: String  // "walk" | "subway" | "bus" | "rail" | "light_rail" | "ferry" | "transit"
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
    public let fareText: String?
    public let legs: [TransitLeg]
    public let mapsUrl: String
}
