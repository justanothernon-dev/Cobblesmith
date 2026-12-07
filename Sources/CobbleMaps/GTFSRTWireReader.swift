import Foundation
import SmithCore

/// The subset of a GTFS Realtime `FeedMessage` that MTA arrivals and alerts need.
struct GTFSRTFeed: Sendable, Equatable {
    var timestamp: Date?
    var tripUpdates: [GTFSRTTripUpdate] = []
    var alerts: [GTFSRTAlert] = []
}

struct GTFSRTTripUpdate: Sendable, Equatable {
    var tripId = ""
    var routeId = ""
    /// GTFS `direction_id`: `0` outbound, `1` inbound.
    var directionId: Int?
    /// NYCT extension direction: `1` north, `3` south.
    var nyctDirection: Int?
    var stops: [GTFSRTStopTime] = []
}

struct GTFSRTStopTime: Sendable, Equatable {
    var stopId = ""
    var arrival: Date?
    var departure: Date?
    var scheduledTrack: String?
    var actualTrack: String?
    var railTrack: String?
    var trainStatus: String?
}

struct GTFSRTAlert: Sendable, Equatable {
    var id = ""
    var activePeriods: [MTAAlertPeriod] = []
    var routeIds: [String] = []
    var effect: Int?
    var header: String?
    var description: String?
}

/// Decodes GTFS Realtime protobuf by field number over `SmithProtobufWireReader`, including the NYCT
/// (`1001`) and MTA Rail (`1005`) extensions. Unknown fields are ignored.
enum GTFSRTWireReader {
    private typealias Reader = SmithProtobufWireReader

    static func decode(_ data: Data) throws -> GTFSRTFeed {
        do {
            var feed = GTFSRTFeed()
            var hasVersion = false
            let root = Reader(data: data)
            var reader = root
            try reader.forEachField { field in
                guard let payload = field.value.bytes else { return }
                switch field.number {
                case 1:
                    try message(payload, in: root) { header in
                        if header.number == 1, text(header.value) != nil { hasVersion = true }
                        if header.number == 3 { feed.timestamp = date(header.value) }
                    }
                case 2: try entity(payload, in: root, into: &feed)
                default: break
                }
            }
            guard hasVersion else { throw MapsTransitError.malformed }
            return feed
        } catch is SmithProtobufWireError {
            throw MapsTransitError.malformed
        }
    }

    /// Visits the fields of one embedded message, one level below `parent`.
    private static func message(
        _ payload: Data, in parent: Reader, visit: (SmithProtobufWireField, Reader) throws -> Void
    ) throws {
        var reader = try parent.nested(payload)
        let level = reader
        try reader.forEachField { try visit($0, level) }
    }

    private static func message(
        _ payload: Data, in parent: Reader, visit: (SmithProtobufWireField) throws -> Void
    ) throws {
        try message(payload, in: parent) { field, _ in try visit(field) }
    }

    private static func date(_ value: SmithProtobufWireValue) -> Date? {
        value.signed.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
    }

    private static func timeRangeDate(_ value: SmithProtobufWireValue) -> Date? {
        value.unsigned.flatMap { $0 <= UInt64(Int64.max) ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
    }

    private static func text(_ value: SmithProtobufWireValue) -> String? {
        value.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func int(_ value: SmithProtobufWireValue) -> Int? {
        value.unsigned.map(Int.init(truncatingIfNeeded:))
    }

    private static func entity(_ payload: Data, in parent: Reader, into feed: inout GTFSRTFeed) throws {
        var id = ""
        var update: GTFSRTTripUpdate?
        var alert: GTFSRTAlert?
        try message(payload, in: parent) { field, level in
            switch (field.number, field.value.bytes) {
            case (1, _): id = field.value.string ?? ""
            case (3, let body?): update = try tripUpdate(body, in: level)
            case (5, let body?): alert = try self.alert(body, in: level)
            default: break
            }
        }
        if let update { feed.tripUpdates.append(update) }
        if var alert {
            alert.id = id
            feed.alerts.append(alert)
        }
    }

    private static func tripUpdate(_ payload: Data, in parent: Reader) throws -> GTFSRTTripUpdate {
        var update = GTFSRTTripUpdate()
        try message(payload, in: parent) { field, level in
            switch (field.number, field.value.bytes) {
            case (1, let body?):
                try message(body, in: level) { trip, tripLevel in
                    switch trip.number {
                    case 1: update.tripId = trip.value.string ?? ""
                    case 5: update.routeId = trip.value.string ?? ""
                    case 6: update.directionId = int(trip.value)
                    case 1001:
                        guard let body = trip.value.bytes else { return }
                        try message(body, in: tripLevel) { nyct in
                            if nyct.number == 3 { update.nyctDirection = int(nyct.value) }
                        }
                    default: break
                    }
                }
            case (2, let body?): update.stops.append(try stopTime(body, in: level))
            default: break
            }
        }
        return update
    }

    private static func stopTime(_ payload: Data, in parent: Reader) throws -> GTFSRTStopTime {
        var stop = GTFSRTStopTime()
        try message(payload, in: parent) { field, level in
            if field.number == 4 { stop.stopId = field.value.string ?? "" }
            guard let body = field.value.bytes else { return }
            switch field.number {
            case 2: try message(body, in: level) { if $0.number == 2 { stop.arrival = date($0.value) } }
            case 3: try message(body, in: level) { if $0.number == 2 { stop.departure = date($0.value) } }
            case 1001, 1005: try stopExtension(body, in: level, rail: field.number == 1005, into: &stop)
            default: break
            }
        }
        return stop
    }

    /// NYCT (`1001`): `1` scheduled track, `2` actual track. MTA Rail (`1005`): `1` track, `2` train status.
    private static func stopExtension(
        _ payload: Data, in parent: Reader, rail: Bool, into stop: inout GTFSRTStopTime
    ) throws {
        var first: String?
        var second: String?
        try message(payload, in: parent) { field in
            if field.number == 1 { first = text(field.value) }
            if field.number == 2 { second = text(field.value) }
        }
        if rail {
            stop.railTrack = first
            stop.trainStatus = second
        } else {
            stop.scheduledTrack = first
            stop.actualTrack = second
        }
    }

    private static func alert(_ payload: Data, in parent: Reader) throws -> GTFSRTAlert {
        var alert = GTFSRTAlert()
        try message(payload, in: parent) { field, level in
            if field.number == 7 { alert.effect = int(field.value) }
            guard let body = field.value.bytes else { return }
            switch field.number {
            case 1:
                var start: Date?
                var end: Date?
                try message(body, in: level) { range in
                    if range.number == 1 { start = timeRangeDate(range.value) }
                    if range.number == 2 { end = timeRangeDate(range.value) }
                }
                alert.activePeriods.append(MTAAlertPeriod(start: start, end: end))
            case 5:
                try message(body, in: level) { selector in
                    if selector.number == 2, let route = text(selector.value) { alert.routeIds.append(route) }
                }
            case 10: alert.header = try translated(body, in: level)
            case 11: alert.description = try translated(body, in: level)
            default: break
            }
        }
        return alert
    }

    /// Picks the first non-empty `en` or `en-*` translation, else the first non-empty translation.
    private static func translated(_ payload: Data, in parent: Reader) throws -> String? {
        var fallback: String?
        var english: String?
        try message(payload, in: parent) { field, level in
            guard field.number == 1, let body = field.value.bytes else { return }
            var value: String?
            var language = ""
            try message(body, in: level) { translation in
                if translation.number == 1 { value = text(translation.value) }
                if translation.number == 2 { language = (translation.value.string ?? "").lowercased() }
            }
            guard let value else { return }
            if fallback == nil { fallback = value }
            if english == nil, language == "en" || language.hasPrefix("en-") { english = value }
        }
        return english ?? fallback
    }
}
