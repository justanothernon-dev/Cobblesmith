import Foundation
import GrannyCore
import IMessage
import PlatformSDK

struct ConversationListingResult: Sendable {
    let conversations: [EngineConversationSnapshot]
    let warnings: [String]
}

struct MessageHistoryRequest: Sendable {
    var minTimestamp: Date?
    var maxTimestamp: Date?
    var cursor: MessagesCursor?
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
    func listConversationsWithWarnings() async throws -> ConversationListingResult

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
        var accumulated: [EngineMessageSnapshot] = []
        var seenIds = Set<String>()
        var eligibleCount = 0
        var turnTracker = IncrementalTurnTracker()
        var previousDate: Int64?
        while true {
            var batch = page.items
            let boundaryDate = page.items.compactMap({ $0.cursor.flatMap(Int64.init) }).min()
            if page.hasMore, let rawDate = boundaryDate {
                guard previousDate.map({ rawDate < $0 }) ?? true else {
                    throw GrannyError(
                        code: "messages_history_incomplete",
                        message: "Could not continue reading Conversation history.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                }
                batch += try await recoverBoundary(
                    api, page: page.items, rawDate: rawDate, conversationID: conversationId
                )
            }
            let mapped = try enrichMessages(batch.map {
                Self.snapshot(message: $0, threadId: conversationId, useRawDate: true)
            })
            var pageEligible: [EngineMessageSnapshot] = []
            for msg in mapped where seenIds.insert(msg.id).inserted {
                accumulated.append(msg)
                if isEligible(msg, request: request) {
                    eligibleCount += 1
                    pageEligible.append(msg)
                }
            }
            turnTracker.prependOlderPage(pageEligible)
            if hasEnoughMessages(eligibleCount: eligibleCount, turnCount: turnTracker.turnCount, request: request) {
                break
            }
            guard page.hasMore, let rawDate = boundaryDate else { break }
            let hasOrdinary = accumulated.contains { !$0.isAction }
            if let minTimestamp = request.minTimestamp, MessagesFormatting.cocoaDate(rawDate) < minTimestamp,
               hasOrdinary || request.minLineCount != nil {
                break
            }
            previousDate = rawDate
            page = try await api.getMessages(
                threadID: conversationId,
                pagination: PlatformSDK.PaginationArg(cursor: String(rawDate), direction: .before)
            )
        }
        return accumulated
    }

    private struct IncrementalTurnTracker {
        var turnCount = 0
        private var oldestSender: String?

        /// Each backward page is strictly older than prior pages; count transitions in O(page) time.
        mutating func prependOlderPage(_ page: [EngineMessageSnapshot]) {
            guard !page.isEmpty else { return }
            let newestFirst = page.sorted {
                MessagesFormatting.MessageSortKey($0) > MessagesFormatting.MessageSortKey($1)
            }
            for msg in newestFirst where oldestSender != msg.senderHandle {
                turnCount += 1
                oldestSender = msg.senderHandle
            }
        }
    }

    private func isEligible(_ msg: EngineMessageSnapshot, request: MessageHistoryRequest) -> Bool {
        guard !msg.isAction else { return false }
        if let maxTimestamp = request.maxTimestamp, msg.timestamp > maxTimestamp { return false }
        let effectiveDate = msg.editedTimestamp.map { max($0, msg.timestamp) } ?? msg.timestamp
        if let minTimestamp = request.minTimestamp, effectiveDate < minTimestamp { return false }
        if let cursor = request.cursor, !cursor.precedes(MessagesCursor(message: msg)) { return false }
        return request.senderFilter?.includes(msg) ?? true
    }

    private func hasEnoughMessages(eligibleCount: Int, turnCount: Int, request: MessageHistoryRequest) -> Bool {
        if let minLines = request.minLineCount {
            let needed = minLines == Int.max ? Int.max : minLines + 1
            if eligibleCount >= needed { return true }
        }
        if let minTurns = request.minTurnCount {
            let neededTurns = minTurns == Int.max ? Int.max : minTurns + 1
            if turnCount >= neededTurns { return true }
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
            recovered += try await Self.hydrateAllParts(api, threadID: conversationID, messageGuid: guid)
        }
        return recovered
    }

    /// Hydrates subject (`_-1`), primary (bare), and indexed (`_1`, `_2`, ...) parts for a SQLite row.
    static func hydrateAllParts(
        _ api: PlatformAPI, threadID: String, messageGuid: String
    ) async throws -> [PlatformSDK.Message] {
        var parts: [PlatformSDK.Message] = []
        if let subject = try await api.getMessage(threadID: threadID, messageID: "\(messageGuid)_-1") {
            parts.append(subject)
        }
        if let primary = try await api.getMessage(threadID: threadID, messageID: messageGuid) {
            parts.append(primary)
        }
        var index = 1
        while true {
            guard let extra = try await api.getMessage(threadID: threadID, messageID: "\(messageGuid)_\(index)") else {
                break
            }
            parts.append(extra)
            index += 1
        }
        return parts
    }
}

// MARK: - Fast search via Beeper searchMessages + bounded indexed SQLite pre-filtering

extension LiveBeeperMessagesEngine {
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        if request.filter.hasMetadata {
            // Probe at most 151 raw joined rows in SQL; only hydrate directly if SQL did NOT hit the limit.
            let sample = try chatStore.indexedSearchRows(matching: request.filter, limit: 151)
            if sample.rows.isEmpty { return FastSearchResult(hits: [], warnings: []) }
            if !sample.hitLimit {
                return try await hydrateCandidates(api, candidates: sample.rows, request: request)
            }
        }
        return try await streamBeeperSearch(api, request: request)
    }

    private func hydrateCandidates(
        _ api: PlatformAPI,
        candidates: [IndexedSearchRow],
        request: FastSearchRequest
    ) async throws -> FastSearchResult {
        var matches: [EngineMessageSnapshot] = []
        var warnings: [String] = []
        let needed = request.limit == Int.max ? Int.max : request.limit + 1
        for row in candidates {
            if matches.count >= needed { break }
            do {
                let parts = try await Self.hydrateAllParts(
                    api, threadID: row.conversationGuid, messageGuid: row.messageGuid
                )
                for raw in parts {
                    let chatId = request.target?.id ?? row.conversationGuid
                    let snap = Self.snapshot(message: raw, threadId: chatId, useRawDate: true)
                    let withRow = withRealRowId(snap, rowId: row.rowId, threadId: chatId)
                    guard request.selection.includes(withRow),
                          withRow.text?.range(of: request.selection.query, options: .caseInsensitive) != nil
                    else { continue }
                    matches.append(withRow)
                }
            } catch {
                warnings.append("Message \(row.messageGuid) could not be read: \(error.localizedDescription)")
            }
        }
        return try await attachConversations(api, messages: matches, target: request.target, warnings: warnings)
    }

    private func streamBeeperSearch(
        _ api: PlatformAPI,
        request: FastSearchRequest
    ) async throws -> FastSearchResult {
        let beeperSender: String? = switch (request.selection.sender.fromMe, request.selection.sender.handles) {
        case (true, _): "me"
        case (false, nil): "others"
        default: nil
        }
        let batchSize = max(min(request.limit, 500) * 2, 25)
        let needed = request.limit == Int.max ? Int.max : request.limit + 1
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
            let enriched = try enrichMessages(page.items.map {
                let snap = Self.snapshot(message: $0, threadId: request.target?.id ?? $0.threadID ?? "",
                                         useRawDate: true)
                return request.target.map { withRealRowId(snap, rowId: snap.rowId, threadId: $0.id) } ?? snap
            })
            for message in enriched where seenIds.insert(message.id).inserted {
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
        let finalMessages = request.target == nil ? await hydrateMissingReactions(api, messages: collected) : collected
        return try await attachConversations(api, messages: finalMessages, target: request.target, warnings: [])
    }

    /// Beeper's unscoped `searchMessages` omits reactions when `threadID` is nil; hydrate them for the matched page.
    private func hydrateMissingReactions(
        _ api: PlatformAPI, messages: [EngineMessageSnapshot]
    ) async -> [EngineMessageSnapshot] {
        var result: [EngineMessageSnapshot] = []
        result.reserveCapacity(messages.count)
        for msg in messages {
            guard msg.reactions.isEmpty, !msg.threadId.isEmpty,
                  let full = try? await api.getMessage(threadID: msg.threadId, messageID: msg.id),
                  let rawReactions = full.reactions, !rawReactions.isEmpty else {
                result.append(msg)
                continue
            }
            let mapped = Self.snapshot(message: full, threadId: msg.threadId, useRawDate: true)
            result.append(EngineMessageSnapshot(
                id: msg.id, rowId: msg.rowId, threadId: msg.threadId, timestamp: msg.timestamp,
                editedTimestamp: msg.editedTimestamp, senderHandle: msg.senderHandle, isFromMe: msg.isFromMe,
                text: msg.text, attachments: msg.attachments, reactions: mapped.reactions,
                linkedMessageId: msg.linkedMessageId, isDeleted: msg.isDeleted, isAction: msg.isAction,
                decodeError: msg.decodeError
            ))
        }
        return result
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
        guard let upperDate = window.effectiveUpperBound else { return nil }
        let baseNano = MessagesFormatting.cocoaNanoseconds(upperDate, rounding: .up)
        let cushion = baseNano <= Int64.max - 1_000_000 ? baseNano + 1_000_000 : Int64.max
        return PlatformSDK.PaginationArg(cursor: "\(cushion),\(Int.max)", direction: .before)
    }

    private static func dateFromSearchCursor(_ cursor: String) -> Date? {
        guard let rawDate = cursor.split(separator: ",", maxSplits: 1).first.flatMap({ Int64($0) }) else {
            return nil
        }
        return MessagesFormatting.cocoaDate(rawDate)
    }

    private func withRealRowId(
        _ msg: EngineMessageSnapshot, rowId: Int64, threadId: String? = nil
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: msg.id, rowId: rowId, threadId: threadId ?? msg.threadId, timestamp: msg.timestamp,
            editedTimestamp: msg.editedTimestamp, senderHandle: msg.senderHandle, isFromMe: msg.isFromMe,
            text: msg.text, attachments: msg.attachments, reactions: msg.reactions,
            linkedMessageId: msg.linkedMessageId, isDeleted: msg.isDeleted, isAction: msg.isAction,
            decodeError: msg.decodeError
        )
    }
}
