import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic in-memory MessagesReadEngine adapter for invented fixture testing.
final class FixtureMessagesReadEngine: MessagesReadEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var conversationsValue: [EngineConversationSnapshot]
    private var messagesByConversationValue: [String: [EngineMessageSnapshot]]
    private var conversationErrorsValue: [String: ConversationInlineError]
    private var listMessagesCallsValue: [String] = []

    /// Conversation IDs whose history was loaded, in call order.
    var listMessagesCalls: [String] { lock.withLock { listMessagesCallsValue } }

    init(
        conversations: [EngineConversationSnapshot] = [],
        messagesByConversation: [String: [EngineMessageSnapshot]] = [:],
        conversationErrors: [String: ConversationInlineError] = [:]
    ) {
        self.conversationsValue = conversations
        self.messagesByConversationValue = messagesByConversation
        self.conversationErrorsValue = conversationErrors
    }

    func listConversations() async throws -> [EngineConversationSnapshot] {
        lock.withLock { conversationsValue }
    }

    func historyChanges(since: Date, before: Date?) async throws -> [String: [String: Date]] {
        lock.withLock {
            let upper = before ?? .distantFuture
            var changes: [String: [String: Date]] = [:]
            for (conversationID, messages) in messagesByConversationValue {
                for message in messages {
                    let candidates = [message.editedTimestamp, message.historyChangeTimestamp]
                        .compactMap { $0 }
                        .filter { $0 >= since && $0 < upper }
                    if let latest = candidates.max() {
                        changes[conversationID, default: [:]][message.id] = latest
                    }
                }
            }
            return changes
        }
    }

    /// Like `chat.db`: each Conversation's latest original Message inside `[since, before)`.
    func windowActivity(since: Date?, before: Date) async throws -> [ConversationActivity] {
        lock.withLock {
            conversationsValue.compactMap { chat in
                let dates = (messagesByConversationValue[chat.id] ?? []).map(\.timestamp)
                    .filter { $0 >= (since ?? .distantPast) && $0 < before }
                return dates.max().map { ConversationActivity(id: chat.id, rowId: chat.rowId, latest: $0) }
            }
        }
    }

    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot] {
        try lock.withLock {
            listMessagesCallsValue.append(conversationId)
            if let error = conversationErrorsValue[conversationId] {
                throw SmithError(
                    code: error.code,
                    message: error.message,
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            return messagesByConversationValue[conversationId] ?? []
        }
    }

    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult {
        lock.withLock {
            var warnings: [String] = []
            let chats = request.target.map { [$0] } ?? conversationsValue
            let hits = chats.flatMap { chat -> [FastSearchHit] in
                if let error = chat.loadError {
                    warnings.append(error.message)
                    return []
                }
                return (messagesByConversationValue[chat.id] ?? []).compactMap { message in
                    guard request.selection.includes(message) else { return nil }
                    guard message.text?.localizedCaseInsensitiveContains(request.selection.query) == true else {
                        return nil
                    }
                    return FastSearchHit(conversation: chat, message: message)
                }
            }.sorted { MessagesCursor(message: $0.message).precedes(MessagesCursor(message: $1.message)) }
            var seen = Set<String>()
            return FastSearchResult(hits: hits.filter { seen.insert($0.message.id).inserted }, warnings: warnings)
        }
    }
}
