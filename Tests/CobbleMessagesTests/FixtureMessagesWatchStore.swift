@testable import CobbleMessages

/// Immutable replay rows and the first unjoined row in an invented Messages database.
final class FixtureMessagesWatchStore: Sendable {
    let maxRowId: Int64
    let rows: [ReplayRowSnapshot]
    let unjoinedRowId: Int64?

    init(maxRowId: Int64 = 0, rows: [ReplayRowSnapshot] = [], unjoinedRowId: Int64? = nil) {
        self.maxRowId = maxRowId
        self.rows = rows
        self.unjoinedRowId = unjoinedRowId
    }
}

protocol WatchEngineFixture: MessagesWatchEngine {
    var store: FixtureMessagesWatchStore { get }
}

extension WatchEngineFixture {
    func currentMaxMessageRowId() throws -> Int64 {
        store.maxRowId
    }

    func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        store.rows.filter { row in
            row.rowId > rowId && (conversationGuids?.contains(row.conversationId) ?? true)
        }.sorted { $0.rowId < $1.rowId }
    }

    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? {
        store.unjoinedRowId.flatMap { $0 > rowId ? $0 : nil }
    }
}
