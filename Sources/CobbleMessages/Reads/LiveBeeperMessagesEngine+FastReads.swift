import Foundation
import SmithCore
import IMessage
import PlatformSDK

struct MessageHistoryPage {
    let messages: [EngineMessageSnapshot]
    let boundary: Int64?
    let hasMore: Bool
}

extension LiveBeeperMessagesEngine {
    func listMessages(
        conversationId: String,
        request: MessageHistoryRequest
    ) async throws -> [EngineMessageSnapshot] {
        try await fetchBoundedMessages(conversationId: conversationId, request: request)
    }

    func historyChanges(since: Date, before: Date? = nil) async throws -> [String: [String: Date]] {
        try chatStore.historyChanges(since: since, before: before)
    }

    func windowActivity(since: Date?, before: Date) async throws -> [ConversationActivity] {
        do {
            return try chatStore.windowActivity(since: since, before: before)
        } catch {
            throw chatStore.mapDatabaseError(error)
        }
    }

    func fetchBoundedMessages(
        conversationId: String,
        request: MessageHistoryRequest
    ) async throws -> [EngineMessageSnapshot] {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let cursorEnd = request.cursor.map { Date(timeIntervalSince1970: (Double($0.timestampMs) + 1) / 1000) }
        let upper = [cursorEnd, request.maxTimestamp].compactMap { $0 }.min()
        let initialBoundary = upper.map {
            let raw = MessagesFormatting.cocoaNanoseconds($0, rounding: .up)
            return raw == Int64.max ? raw : raw + 1
        }
        return try await fetchBoundedMessages(
            conversationId: conversationId,
            request: request,
            initialBoundary: initialBoundary,
            loadPage: { cursor, hasLookahead in
                let page: PlatformSDK.Paginated<PlatformSDK.Message>
                do {
                    page = try await api.getMessages(
                        threadID: conversationId,
                        pagination: cursor.map { .init(cursor: String($0), direction: .before) }
                    )
                } catch {
                    throw chatStore.mapDatabaseError(error)
                }
                var boundary = page.items.compactMap { $0.cursor.flatMap(Int64.init) }.min()
                if page.hasMore && boundary == nil {
                    // The pinned Beeper SDK reads 20 raw rows per backward page before mapping.
                    boundary = try chatStore.oldestJoinDateBefore(
                        conversationID: conversationId, beforeRawDate: cursor, limit: 20
                    )
                }
                var messages = try snapshots(page.items, conversationID: conversationId)
                if page.hasMore, let boundary, cursor.map({ boundary < $0 }) ?? true {
                    messages += try await recoverBoundary(
                        api, page: messages, rawDate: boundary, conversationID: conversationId,
                        hasLookahead: hasLookahead
                    )
                }
                return MessageHistoryPage(messages: messages, boundary: boundary, hasMore: page.hasMore)
            },
            changedDates: { guids in try chatStore.messageDates(guids: guids, conversationID: conversationId) },
            loadMessages: { guids in
                var rawParts: [PlatformSDK.Message] = []
                for guid in guids {
                    rawParts += try await Self.hydrateAllParts(api, threadID: conversationId, messageGuid: guid)
                }
                return try snapshots(rawParts, conversationID: conversationId)
            }
        )
    }

    func fetchBoundedMessages(
        conversationId: String,
        request: MessageHistoryRequest,
        initialBoundary: Int64? = nil,
        loadPage: (Int64?, ([EngineMessageSnapshot]) -> Bool) async throws -> MessageHistoryPage,
        changedDates: (([String]) throws -> [String: Date])? = nil,
        loadMessages: ([String]) async throws -> [EngineMessageSnapshot]
    ) async throws -> [EngineMessageSnapshot] {
        let changes = try resolveHistoryChanges(for: request, conversationId: conversationId)
        var accumulated: [EngineMessageSnapshot] = []
        var seenIds = Set<String>()
        var previousDate = initialBoundary
        while true {
            try Task.checkCancellation()
            let page = try await loadPage(previousDate, { candidates in
                hasHistoryLookahead(accumulated + candidates.map { withChange($0, changes: changes) }, request: request)
            })
            let advances = page.boundary.map { boundary in previousDate.map { boundary < $0 } ?? true } ?? false
            if page.hasMore && !advances {
                throw SmithError(
                    code: "messages_history_incomplete",
                    message: "Could not continue reading Conversation history.",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            accumulated += page.messages.compactMap { message in
                seenIds.insert(message.id).inserted ? withChange(message, changes: changes) : nil
            }
            if hasHistoryLookahead(accumulated, request: request) { break }
            guard page.hasMore, let rawDate = page.boundary else { break }
            if let minTimestamp = request.minTimestamp, MessagesFormatting.cocoaDate(rawDate) < minTimestamp {
                break
            }
            previousDate = rawDate
        }
        let seenGuids = Set(seenIds.map { messageGUID(fromID: $0) })
        let missing = changes.filter { !seenGuids.contains($0.key) }
        guard !missing.isEmpty else { return accumulated }
        let recovered = try await recoverHistoryChanges(
            missing, accumulated: accumulated, request: request,
            changedDates: changedDates, loadMessages: loadMessages
        )
        return accumulated + recovered
    }

    private func resolveHistoryChanges(
        for request: MessageHistoryRequest,
        conversationId: String
    ) throws -> [String: Date] {
        switch request.historyChanges {
        case .off: return [:]
        case .known(let map): return map
        case .lookUp:
            guard let since = request.minTimestamp else { return [:] }
            return try chatStore.historyChanges(
                since: since, before: request.maxTimestamp, conversationID: conversationId
            )[conversationId] ?? [:]
        }
    }

    private func recoverHistoryChanges(
        _ changes: [String: Date],
        accumulated: [EngineMessageSnapshot],
        request: MessageHistoryRequest,
        changedDates: (([String]) throws -> [String: Date])?,
        loadMessages: ([String]) async throws -> [EngineMessageSnapshot]
    ) async throws -> [EngineMessageSnapshot] {
        let missing = changes.keys.sorted()
        guard let changedDates else {
            return try await loadMessages(missing).compactMap { markChange($0, changes: changes, request: request) }
        }
        let dates = try changedDates(missing)
        var recovered: [EngineMessageSnapshot] = []
        var cutoff = previewCutoff(accumulated, request: request)
        let ordered = dates.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        for (guid, date) in ordered {
            try Task.checkCancellation()
            if let cutoff, date < cutoff { break }
            let parts = try await loadMessages([guid]).compactMap { markChange($0, changes: changes, request: request) }
            recovered += parts
            if !parts.isEmpty { cutoff = previewCutoff(accumulated + recovered, request: request) }
        }
        return recovered
    }

    private func withChange(_ message: EngineMessageSnapshot, changes: [String: Date]) -> EngineMessageSnapshot {
        var message = message
        message.historyChangeTimestamp = changes[messageGUID(fromID: message.id)]
        return message
    }

    private func markChange(
        _ message: EngineMessageSnapshot, changes: [String: Date], request: MessageHistoryRequest
    ) -> EngineMessageSnapshot? {
        let changed = withChange(message, changes: changes)
        return isInWindow(changed, request: request) ? changed : nil
    }

    private func previewCutoff(_ messages: [EngineMessageSnapshot], request: MessageHistoryRequest) -> Date? {
        let inWindow = messages.filter { isInWindow($0, request: request) }
        let preview = MessagesReadService.preview(
            inWindow, sender: request.senderFilter ?? .init(),
            lines: request.maxMessages, turns: request.minTurnCount
        )
        return preview.olderCursor == nil ? nil : preview.groups.first?.first?.timestamp
    }

    private func isInWindow(_ msg: EngineMessageSnapshot, request: MessageHistoryRequest) -> Bool {
        guard msg.isDisplayable else { return false }
        guard msg.isActive(
            from: request.minTimestamp, to: request.maxTimestamp, includeChanges: request.historyChanges.isEnabled
        ) else { return false }
        return request.cursor?.precedes(MessagesCursor(message: msg)) ?? true
    }

    private func snapshots(_ messages: [PlatformSDK.Message], conversationID: String) throws
        -> [EngineMessageSnapshot] {
        try enrichMessages(messages.map { Self.snapshot(message: $0, threadId: conversationID, useRawDate: true) })
    }

    private func recoverBoundary(
        _ api: PlatformAPI, page: [EngineMessageSnapshot], rawDate: Int64,
        conversationID: String, hasLookahead: ([EngineMessageSnapshot]) -> Bool
    ) async throws -> [EngineMessageSnapshot] {
        guard !hasLookahead(page) else { return [] }
        let seen = Set(page.map { messageGUID(fromID: $0.id) })
        let missing = try chatStore.messageGuids(conversationID: conversationID, rawDate: rawDate)
            .filter { !seen.contains($0) }
        var recovered: [EngineMessageSnapshot] = []
        // Backward SDK pages and this query use descending ROWID for a date tie. Read only
        // enough remaining siblings to prove the visible preview and its continuation.
        for guid in missing {
            try Task.checkCancellation()
            let parts = try await Self.hydrateAllParts(api, threadID: conversationID, messageGuid: guid)
            guard !parts.isEmpty else { continue }
            recovered += try snapshots(parts, conversationID: conversationID)
            if hasLookahead(page + recovered) { break }
        }
        return recovered
    }

    private func hasHistoryLookahead(_ messages: [EngineMessageSnapshot], request: MessageHistoryRequest) -> Bool {
        // Only an original Message inside the window can decide the last speaker; an edit or retraction cannot.
        if request.requiresLastSpeaker && !messages.contains(where: {
            !$0.isAction && !$0.isRetracted
                && $0.isActive(from: request.minTimestamp, to: request.maxTimestamp, includeChanges: false)
        }) { return false }
        return previewCutoff(messages, request: request) != nil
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

// MARK: - Native search

extension LiveBeeperMessagesEngine {
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let sender = request.selection.sender.fromMe.map { $0 ? "me" : "others" }
        let batchSize = max(min(request.limit, 500) * 2, 25)
        return try await collectSearchHits(
            request,
            loadPage: { cursor in
                let page: PlatformSDK.PaginatedWithCursors<PlatformSDK.Message>
                do {
                    page = try await api.searchMessages(
                        typed: request.selection.query, threadID: request.target?.id,
                        mediaOnly: request.selection.mediaOnly, sender: sender,
                        pagination: cursor.map { .init(cursor: $0, direction: .before) }, limit: batchSize
                    )
                } catch {
                    throw chatStore.mapDatabaseError(error)
                }
                let messages = try enrichMessages(page.items.map {
                    let snap = Self.snapshot(message: $0, threadId: $0.threadID ?? "", useRawDate: true)
                    return request.target.map { withRealRowId(snap, rowId: snap.rowId, threadId: $0.id) } ?? snap
                })
                return (messages, page.hasMore ? page.oldestCursor : nil)
            },
            loadConversation: { id in try await api.getThread(threadID: id).map(Self.snapshot(thread:)) }
        )
    }

    func collectSearchHits(
        _ request: FastSearchRequest,
        loadPage: (String?) async throws -> (messages: [EngineMessageSnapshot], nextCursor: String?),
        loadConversation: (String) async throws -> EngineConversationSnapshot?
    ) async throws -> FastSearchResult {
        let needed = request.limit == Int.max ? Int.max : request.limit + 1
        var pagination = initialSearchPagination(window: request.selection.window)
        var hits: [FastSearchHit] = []
        var warnings: [String] = []
        var chats: [String: EngineConversationSnapshot] = [:]
        var missingChats = Set<String>()
        if let target = request.target { chats[target.id] = target }
        var seenIds = Set<String>()
        while true {
            try Task.checkCancellation()
            let page = try await loadPage(pagination)
            let eligible = page.messages.filter { request.selection.includes($0) && !seenIds.contains($0.id) }
            let attached = await attachConversations(
                eligible, chats: &chats, missing: &missingChats, warnings: &warnings, load: loadConversation
            )
            hits += attached.filter { seenIds.insert($0.message.id).inserted }
            guard let nextCursor = page.nextCursor, Self.searchCursorAdvances(nextCursor, from: pagination)
            else { break }
            if let since = request.selection.window.since,
               let cursorDate = Self.dateFromSearchCursor(nextCursor), cursorDate < since { break }
            if hits.count >= needed { break }
            pagination = nextCursor
        }
        hits.sort { MessagesCursor(message: $0.message).precedes(MessagesCursor(message: $1.message)) }
        return FastSearchResult(hits: hits, warnings: warnings)
    }

    private func attachConversations(
        _ messages: [EngineMessageSnapshot], chats: inout [String: EngineConversationSnapshot],
        missing: inout Set<String>, warnings: inout [String],
        load: (String) async throws -> EngineConversationSnapshot?
    ) async -> [FastSearchHit] {
        for id in Set(messages.map(\.threadId)).sorted() where chats[id] == nil && !missing.contains(id) {
            do {
                if let chat = try await load(id), chat.loadError == nil {
                    chats[id] = chat
                    continue
                }
                warnings.append("Conversation \(id) could not be loaded.")
            } catch {
                warnings.append("Conversation \(id) could not be read: \(error.localizedDescription)")
            }
            missing.insert(id)
        }
        return messages.compactMap { message in
            chats[message.threadId].map { FastSearchHit(conversation: $0, message: message) }
        }
    }

    private static func searchCursorAdvances(_ next: String, from previous: String?) -> Bool {
        let nextKey = next.split(separator: ",", omittingEmptySubsequences: false).compactMap { Int64($0) }
        guard nextKey.count == 2 else { return false }
        guard let previous else { return true }
        let previousKey = previous.split(separator: ",").compactMap { Int64($0) }
        return nextKey.lexicographicallyPrecedes(previousKey)
    }

    private func initialSearchPagination(window: MessageReadWindow) -> String? {
        guard let upperDate = window.effectiveUpperBound else { return nil }
        let baseNano = MessagesFormatting.cocoaNanoseconds(upperDate, rounding: .up)
        let cushion = baseNano <= Int64.max - 1_000_000 ? baseNano + 1_000_000 : Int64.max
        return "\(cushion),\(Int.max)"
    }

    private static func dateFromSearchCursor(_ cursor: String) -> Date? {
        guard let rawDate = cursor.split(separator: ",", maxSplits: 1).first.flatMap({ Int64($0) }) else {
            return nil
        }
        return MessagesFormatting.cocoaDate(rawDate)
    }

    func fetchThreads(api: PlatformAPI, matchingIDs ids: Set<String>) async -> [EngineConversationSnapshot] {
        var snapshots: [EngineConversationSnapshot] = []
        for id in ids.sorted() {
            do {
                if let thread = try await api.getThread(threadID: id) {
                    snapshots.append(Self.snapshot(thread: thread))
                }
            } catch {
                let inline = ConversationInlineError(code: "messages_load_failed", message: error.localizedDescription)
                snapshots.append(EngineConversationSnapshot(id: id, loadError: inline))
            }
        }
        return snapshots
    }
}
