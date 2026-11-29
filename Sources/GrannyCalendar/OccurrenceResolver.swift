import Foundation
import GrannyCore

/// Encodes the original scheduled date, which EventKit preserves when an Occurrence moves.
struct OccurrenceResolver {
    private static let prefix = "occurrence:"
    let store: any CalendarStore

    private struct Address: Codable {
        let eventIdentifier: String
        let originalStart: Date
        // A detached event may be outside the predicate for its original date.
        let movedStart: Date?
    }

    static func id(for event: CalendarEventRecord) -> String {
        guard let originalStart = event.canonicalOccurrenceStart else { return event.eventIdentifier }
        let address = Address(
            eventIdentifier: event.eventIdentifier,
            originalStart: originalStart,
            movedStart: originalStart == event.startDate ? nil : event.startDate
        )
        // This payload contains only strings and dates from the store, which are JSON-encodable.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(address)) ?? Data()
        return prefix + data.base64EncodedString()
    }

    func resolve(_ id: String) throws -> CalendarEventRecord {
        guard let event = try find(id) else {
            throw GrannyError(code: "event_not_found", message: "No Event matched the ID.", exitCode: .notFound)
        }
        return event
    }

    func find(_ id: String) throws -> CalendarEventRecord? {
        guard id.hasPrefix(Self.prefix) else {
            let candidates = try store.fetchEventCandidates(eventIdentifier: id, occurrenceDate: nil)
            if candidates.contains(where: { $0.canonicalOccurrenceStart != nil }) {
                throw usageError("Use the Occurrence ID returned by a Calendar list or search command.")
            }
            return try unique(candidates)
        }

        let token = String(id.dropFirst(Self.prefix.count))
        guard let bytes = Data(base64Encoded: token),
              let address = try? JSONDecoder().decode(Address.self, from: bytes),
              !address.eventIdentifier.isEmpty else {
            throw usageError("Invalid Occurrence ID. Use the ID returned by a Calendar list or search command.")
        }
        var candidates = try store.fetchEventCandidates(
            eventIdentifier: address.eventIdentifier, occurrenceDate: address.originalStart
        )
        if let moved = address.movedStart, moved != address.originalStart {
            candidates += try store.fetchEventCandidates(
                eventIdentifier: address.eventIdentifier, occurrenceDate: moved
            )
        }

        let exact = candidates.filter { $0.canonicalOccurrenceStart == address.originalStart }
        let detached = exact.filter(\.isDetached)
        return try unique(detached.isEmpty ? exact : detached)
    }

    private func unique(_ candidates: [CalendarEventRecord]) throws -> CalendarEventRecord? {
        guard let first = candidates.first else { return nil }
        guard candidates.allSatisfy({ $0 == first }) else {
            throw GrannyError(
                code: "ambiguous_target",
                message: "Multiple Events matched the ID.",
                exitCode: .ambiguousTarget
            )
        }
        return first
    }
}

extension CalendarEventRecord {
    var canonicalOccurrenceStart: Date? {
        if let occurrenceDate { return occurrenceDate }
        return isRecurring || isDetached ? startDate : nil
    }
}
