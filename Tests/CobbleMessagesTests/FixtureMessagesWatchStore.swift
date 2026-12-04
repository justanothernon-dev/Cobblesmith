import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic in-memory `MessagesWatchStore` for replay and restore-guard tests.
final class FixtureMessagesWatchStore: MessagesWatchStore, @unchecked Sendable {
    private let lock = NSLock()
    var unjoinedRowId: Int64?
    private var maxRowIdValue: Int64
    private var rowsValue: [ReplayRowSnapshot]

    init(maxRowId: Int64 = 0, rows: [ReplayRowSnapshot] = []) {
        self.maxRowIdValue = maxRowId
        self.rowsValue = rows
    }

    func currentMaxMessageRowId() throws -> Int64 {
        lock.withLock { maxRowIdValue }
    }

    func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        lock.withLock {
            rowsValue
                .filter { row in
                    row.rowId > rowId && (conversationGuids == nil || conversationGuids!.contains(row.conversationId))
                }
                .sorted { $0.rowId < $1.rowId }
        }
    }
}

extension FixtureMessagesWatchStore: MessagesWatchGapStore {
    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? {
        unjoinedRowId.flatMap { $0 > rowId ? $0 : nil }
    }
}
