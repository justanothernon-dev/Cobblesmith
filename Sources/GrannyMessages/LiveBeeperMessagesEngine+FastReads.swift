import Foundation
import GrannyCore
import IMessage
import PlatformSDK

struct MessageHistoryRequest: Sendable {
    var minTimestamp: Date?
    var maxTimestamp: Date?
    var minTurnCount: Int?
    var minLineCount: Int?
    var senderFilter: MessageSenderFilter?
}

struct FastSearchHit: Sendable {
    let conversation: EngineConversationSnapshot
    let message: EngineMessageSnapshot
}

struct FastSearchResult: Sendable {
    let hits: [FastSearchHit]
    let warnings: [String]
}

struct FastSearchRequest: Sendable {
    let selection: SearchSelection
    let target: EngineConversationSnapshot?
    let filter: IndexedSearchFilter
    let limit: Int
}

/// Internal acceleration seam implemented by `LiveBeeperMessagesEngine` so live reads stay bounded
/// while keeping `MessagesReadEngine` and fixture tests simple.
protocol MessagesAcceleratedReadEngine: MessagesReadEngine {
    func listMessages(
        conversationId: String,
        request: MessageHistoryRequest
    ) async throws -> [EngineMessageSnapshot]

    func fastSearch(
        _ request: FastSearchRequest
    ) async throws -> FastSearchResult
}

extension LiveBeeperMessagesEngine: MessagesAcceleratedReadEngine {
    func listMessages(
        conversationId: String,
        request: MessageHistoryRequest
    ) async throws -> [EngineMessageSnapshot] {
        try await fetchBoundedMessages(conversationId: conversationId, request: request)
    }

    func fetchBoundedMessages(
        conversationId: String,
        request: MessageHistoryRequest
    ) async throws -> [EngineMessageSnapshot] {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        var page = try await api.getMessages(threadID: conversationId, pagination: nil)
        var rawMessages: [PlatformSDK.Message] = []
        var previousDate: Int64?
        while true {
            rawMessages += page.items
            if shouldStopPaging(rawMessages, conversationId: conversationId, request: request) { break }
            guard page.hasMore else { break }
            guard let rawDate = page.items.compactMap({ $0.cursor.flatMap(Int64.init) }).min(),
                  previousDate.map({ rawDate < $0 }) ?? true else {
                throw GrannyError(
                    code: "messages_history_incomplete",
                    message: "Could not continue reading Conversation history.",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            rawMessages += try await recoverBoundary(
                api, page: page.items, rawDate: rawDate, conversationID: conversationId
            )
            if let minTimestamp = request.minTimestamp, MessagesFormatting.cocoaDate(rawDate) < minTimestamp {
                break
            }
            previousDate = rawDate
            page = try await api.getMessages(
                threadID: conversationId,
                pagination: PlatformSDK.PaginationArg(cursor: String(rawDate), direction: .before)
            )
        }
        let snapshots = deduplicateMessages(
            rawMessages.map { Self.snapshot(message: $0, threadId: conversationId, useRawDate: true) }
        )
        return enrichMessages(snapshots)
    }

    private func shouldStopPaging(
        _ messages: [PlatformSDK.Message],
        conversationId: String,
        request: MessageHistoryRequest
    ) -> Bool {
        let snapshots = messages.map { Self.snapshot(message: $0, threadId: conversationId, useRawDate: true) }
        let eligible = snapshots.filter { msg in
            guard !msg.isAction else { return false }
            if let maxTimestamp = request.maxTimestamp, msg.timestamp > maxTimestamp { return false }
            if let minTimestamp = request.minTimestamp, msg.timestamp < minTimestamp { return false }
            return request.senderFilter?.includes(msg) ?? true
        }
        if let minLines = request.minLineCount, eligible.count >= minLines + 1 {
            return true
        }
        if let minTurns = request.minTurnCount {
            // Require one extra turn boundary so the oldest returned turn is guaranteed complete.
            let turns = MessagesReadService.groupTurns(eligible)
            if turns.count >= minTurns + 1 { return true }
        }
        return false
    }

    private func recoverBoundary(
        _ api: PlatformAPI,
        page: [PlatformSDK.Message],
        rawDate: Int64,
        conversationID: String
    ) async throws -> [PlatformSDK.Message] {
        let seen = Set(page.map { messageGUID(fromID: $0.id) })
        let missing = try chatStore.messageGuids(conversationID: conversationID, rawDate: rawDate)
            .filter { !seen.contains($0) }
        guard !missing.isEmpty else { return [] }
        let reverse = try await api.getMessages(
            threadID: conversationID,
            pagination: PlatformSDK.PaginationArg(cursor: String(rawDate - 1), direction: .after)
        )
        let missingSet = Set(missing)
        var recovered = reverse.items.filter { missingSet.contains(messageGUID(fromID: $0.id)) }
        let recoveredGuids = Set(recovered.map { messageGUID(fromID: $0.id) })
        for guid in missing where !recoveredGuids.contains(guid) {
            if let message = try await api.getMessage(threadID: conversationID, messageID: guid) {
                recovered.append(message)
            }
        }
        return recovered
    }

    private func deduplicateMessages(_ messages: [EngineMessageSnapshot]) -> [EngineMessageSnapshot] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0.id).inserted }
    }
}

// MARK: - Fast search via Beeper searchMessages + indexed SQLite pre-filtering

extension LiveBeeperMessagesEngine {
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let indexedSet: Set<String>?
        if request.filter.hasMetadata {
            let candidates = try chatStore.indexedSearchRows(matching: request.filter)
            if candidates.isEmpty { return FastSearchResult(hits: [], warnings: []) }
            if candidates.count <= 150 {
                return try await hydrateCandidates(api, candidates: candidates, request: request)
            }
            indexedSet = Set(candidates.map(\.messageGuid))
        } else {
            indexedSet = nil
        }
        return try await streamBeeperSearch(api, request: request, indexedGuids: indexedSet)
    }

    private func hydrateCandidates(
        _ api: PlatformAPI,
        candidates: [IndexedSearchRow],
        request: FastSearchRequest
    ) async throws -> FastSearchResult {
        var matches: [EngineMessageSnapshot] = []
        var warnings: [String] = []
        let needed = request.limit + 1
        for row in candidates {
            if matches.count >= needed { break }
            do {
                guard let raw = try await api.getMessage(
                    threadID: row.conversationGuid, messageID: row.messageGuid
                ) else { continue }
                let snap = Self.snapshot(message: raw, threadId: row.conversationGuid, useRawDate: true)
                let withRow = withRealRowId(snap, rowId: row.rowId)
                guard request.selection.includes(withRow),
                      withRow.text?.range(of: request.selection.query, options: .caseInsensitive) != nil
                else { continue }
                matches.append(withRow)
            } catch {
                warnings.append("Message \(row.messageGuid) could not be read: \(error.localizedDescription)")
            }
        }
        return try await attachConversations(api, messages: matches, target: request.target, warnings: warnings)
    }

    private func streamBeeperSearch(
        _ api: PlatformAPI,
        request: FastSearchRequest,
        indexedGuids: Set<String>?
    ) async throws -> FastSearchResult {
        let beeperSender: String? = switch (request.selection.sender.fromMe, request.selection.sender.handles) {
        case (true, _): "me"
        case (false, nil): "others"
        default: nil
        }
        let batchSize = max(request.limit * 2, 25)
        let needed = request.limit + 1
        var pagination = initialSearchPagination(window: request.selection.window)
        var collected: [EngineMessageSnapshot] = []
        var seenIds = Set<String>()
        while collected.count < needed {
            let page = try await api.searchMessages(
                typed: request.selection.query,
                threadID: request.target?.id,
                mediaOnly: request.selection.mediaOnly,
                sender: beeperSender,
                pagination: pagination,
                limit: batchSize
            )
            let enriched = enrichMessages(page.items.map {
                Self.snapshot(message: $0, threadId: $0.threadID ?? request.target?.id ?? "", useRawDate: true)
            })
            for message in enriched where seenIds.insert(message.id).inserted {
                let guid = messageGUID(fromID: message.id)
                if let indexedGuids, !indexedGuids.contains(guid) { continue }
                guard request.selection.includes(message),
                      message.text?.range(of: request.selection.query, options: .caseInsensitive) != nil
                else { continue }
                collected.append(message)
            }
            guard page.hasMore, let nextCursor = page.oldestCursor, !nextCursor.isEmpty else { break }
            if let since = request.selection.window.since,
               let cursorDate = Self.dateFromSearchCursor(nextCursor), cursorDate < since {
                break
            }
            if pagination?.cursor == nextCursor { break }
            pagination = PlatformSDK.PaginationArg(cursor: nextCursor, direction: .before)
        }
        return try await attachConversations(api, messages: collected, target: request.target, warnings: [])
    }

    private func attachConversations(
        _ api: PlatformAPI,
        messages: [EngineMessageSnapshot],
        target: EngineConversationSnapshot?,
        warnings initialWarnings: [String]
    ) async throws -> FastSearchResult {
        var warnings = initialWarnings
        var chatMap: [String: EngineConversationSnapshot] = [:]
        if let target { chatMap[target.id] = target }
        let missingIds = Set(messages.map(\.threadId)).filter { !$0.isEmpty && chatMap[$0] == nil }
        for chatId in missingIds.sorted() {
            do {
                if let thread = try await api.getThread(threadID: chatId) {
                    chatMap[chatId] = Self.snapshot(thread: thread)
                } else {
                    warnings.append("Conversation \(chatId) could not be loaded.")
                }
            } catch {
                warnings.append("Conversation \(chatId) could not be read: \(error.localizedDescription)")
            }
        }
        var hits = messages.compactMap { msg -> FastSearchHit? in
            guard let chat = chatMap[msg.threadId] else { return nil }
            return FastSearchHit(conversation: chat, message: msg)
        }
        hits.sort { MessagesCursor(message: $0.message).precedes(MessagesCursor(message: $1.message)) }
        var seen = Set<String>()
        return FastSearchResult(hits: hits.filter { seen.insert($0.message.id).inserted }, warnings: warnings)
    }

    private func initialSearchPagination(window: MessageReadWindow) -> PlatformSDK.PaginationArg? {
        // Add a 1 ms cushion so equal-timestamp ties are never skipped before exact cursor filtering.
        if let upperDate = window.effectiveUpperBound {
            let rawNano = Int64((upperDate.timeIntervalSinceReferenceDate * 1_000_000_000).rounded(.up)) + 1_000_000
            return PlatformSDK.PaginationArg(cursor: "\(rawNano),\(Int.max)", direction: .before)
        }
        return nil
    }

    private static func dateFromSearchCursor(_ cursor: String) -> Date? {
        guard let rawDate = cursor.split(separator: ",", maxSplits: 1).first.flatMap({ Int64($0) }) else {
            return nil
        }
        return MessagesFormatting.cocoaDate(rawDate)
    }

    private func withRealRowId(_ msg: EngineMessageSnapshot, rowId: Int64) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: msg.id, rowId: rowId, threadId: msg.threadId, timestamp: msg.timestamp,
            editedTimestamp: msg.editedTimestamp, senderHandle: msg.senderHandle, isFromMe: msg.isFromMe,
            text: msg.text, attachments: msg.attachments, reactions: msg.reactions,
            linkedMessageId: msg.linkedMessageId, isDeleted: msg.isDeleted, isAction: msg.isAction,
            decodeError: msg.decodeError
        )
    }
}
