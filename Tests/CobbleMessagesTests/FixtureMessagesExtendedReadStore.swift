import Foundation
import SmithCore
@testable import CobbleMessages

/// In-memory fixture implementation of `MessagesExtendedReadStore` for deterministic tests.
final class FixtureMessagesExtendedReadStore: MessagesExtendedReadStore, @unchecked Sendable {
    private let lock = NSLock()
    private let handleToGuids: [String: [String]]
    private let indexedMessages: [EngineMessageSnapshot]

    init(
        handleToGuids: [String: [String]] = [:],
        indexedMessages: [EngineMessageSnapshot] = []
    ) {
        self.handleToGuids = handleToGuids
        self.indexedMessages = indexedMessages
    }

    func conversationGuids(matchingHandles handles: Set<String>) throws -> [String] {
        lock.withLock {
            var ordered: [String] = []
            var seen = Set<String>()
            for handle in handles.sorted() {
                for guid in handleToGuids[handle] ?? [] where seen.insert(guid).inserted {
                    ordered.append(guid)
                }
            }
            return ordered
        }
    }

    func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]? {
        lock.withLock {
            guard filter.hasMetadata, !indexedMessages.isEmpty else { return nil }
            let senderKeys = filter.senderHandles.map { Set($0.flatMap(MessagesHandle.keys)) }
            return indexedMessages.filter { msg in
                if let conversationGuid = filter.conversationGuid, msg.threadId != conversationGuid { return false }
                if let fromMe = filter.fromMe, msg.isFromMe != fromMe { return false }
                if let senderKeys, senderKeys.isDisjoint(with: MessagesHandle.keys(msg.senderHandle)) {
                    return false
                }
                if let since = filter.since, msg.timestamp < since { return false }
                if let before = filter.before, msg.timestamp > before { return false }
                if filter.mediaOnly && msg.attachments.isEmpty { return false }
                return true
            }.sorted {
                ($0.timestamp, $0.rowId) > ($1.timestamp, $1.rowId)
            }.map(\.id)
        }
    }
}
