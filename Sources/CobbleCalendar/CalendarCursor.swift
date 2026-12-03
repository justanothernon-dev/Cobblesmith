import Foundation

/// A continuation based on Event ordering, so deleting earlier Events cannot shift the next page.
struct CalendarCursor: Codable, Comparable {
    let start: Date
    let id: String

    init(_ event: CalendarEventRecord) {
        start = event.startDate
        id = OccurrenceResolver.id(for: event)
    }

    init(token: String) throws {
        guard let data = Data(base64Encoded: token),
              let cursor = try? JSONDecoder().decode(Self.self, from: data), !cursor.id.isEmpty else {
            throw usageError("Invalid --cursor value. Pass meta.nextCursor from the previous page.")
        }
        self = cursor
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.start, lhs.id) < (rhs.start, rhs.id)
    }

    func token() throws -> String {
        try JSONEncoder().encode(self).base64EncodedString()
    }

    static func page(
        _ records: [CalendarEventRecord], after cursor: Self?, limit: Int?
    ) -> (events: [(event: CalendarEventRecord, cursor: Self)], next: Self?) {
        var seen: Set<String> = []
        let entries = records.map { (event: $0, cursor: Self($0)) }
            .sorted { $0.cursor < $1.cursor }
            .filter { entry in
                seen.insert(entry.cursor.id).inserted && (cursor.map { entry.cursor > $0 } ?? true)
            }
        guard let limit, entries.count > limit else { return (entries, nil) }
        let page = Array(entries.prefix(limit))
        return (page, page.last?.cursor)
    }
}
