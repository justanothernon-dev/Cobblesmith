import Foundation

/// Every NYC MTA URL `CobbleMaps` contacts, and which Transit Feed carries which line.
enum MTAFeedCatalog {
    static let realtimeBase = "https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/"
    static let staticBase = "https://rrgtfsfeeds.s3.amazonaws.com/"

    /// Subway Transit Feeds in catalog order, each with the route IDs it carries.
    static let subwayFeeds: [(feed: String, lines: Set<String>)] = [
        ("nyct%2Fgtfs", ["1", "2", "3", "4", "5", "6", "6X", "7", "7X", "GS", "S"]),
        ("nyct%2Fgtfs-ace", ["A", "C", "E", "H", "FS", "SR"]),
        ("nyct%2Fgtfs-bdfm", ["B", "D", "F", "FX", "M"]),
        ("nyct%2Fgtfs-g", ["G"]),
        ("nyct%2Fgtfs-jz", ["J", "Z"]),
        ("nyct%2Fgtfs-l", ["L"]),
        ("nyct%2Fgtfs-nqrw", ["N", "Q", "R", "W"]),
        ("nyct%2Fgtfs-si", ["SI", "SIR"])
    ]
    static let railFeeds: [MTASystem: String] = [.lirr: "lirr%2Fgtfs-lirr", .mnr: "mnr%2Fgtfs-mnr"]
    static let alertFeeds: [MTAAlertSystem: String] = [
        .subway: "camsys%2Fsubway-alerts", .lirr: "camsys%2Flirr-alerts",
        .mnr: "camsys%2Fmnr-alerts", .all: "camsys%2Fall-alerts"
    ]

    static var realtimeFeeds: [String] {
        subwayFeeds.map(\.feed) + railFeeds.values.sorted() + alertFeeds.values.sorted()
    }

    static func staticArchive(for system: MTASystem) -> String {
        switch system {
        case .subway: "gtfs_subway.zip"
        case .lirr: "gtfslirr.zip"
        case .mnr: "gtfsmnr.zip"
        }
    }

    /// The Transit Feeds that carry `lines` on `system`. An empty or unknown set selects every feed.
    static func arrivalFeeds(system: MTASystem, lines: Set<String>) -> [String] {
        guard system == .subway else { return railFeeds[system].map { [$0] } ?? [] }
        let matching = subwayFeeds.filter { !$0.lines.isDisjoint(with: lines) }.map(\.feed)
        return matching.isEmpty ? subwayFeeds.map(\.feed) : matching
    }

    static func isSubwayLine(_ line: String) -> Bool { subwayFeeds.contains { $0.lines.contains(line) } }

    static func realtimeURL(_ feed: String) -> URL? { URL(string: realtimeBase + feed) }

    static func staticURL(for system: MTASystem) -> URL? { URL(string: staticBase + staticArchive(for: system)) }
}
