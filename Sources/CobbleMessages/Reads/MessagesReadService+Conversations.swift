import Foundation
import SmithCore

extension MessagesReadService {
    public func unread(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        try await readConversations(.unread, options: options)
    }

    public func recent(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        try await readConversations(.recent, options: options)
    }

    public func owe(
        _ options: MessagesReadOptions = MessagesReadOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        try await readConversations(.owe, options: options)
    }

    private enum ConversationRead {
        case unread, recent, owe

        var defaultLimit: Int {
            switch self {
            case .unread: 15
            case .recent: 15
            case .owe: 15
            }
        }
    }

    private func readConversations(
        _ kind: ConversationRead, options: MessagesReadOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let limit = try Self.positive(options.limit ?? kind.defaultLimit, flag: "--limit")
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let changes = try await recentHistoryChanges(kind, window: window)
        let includeUndated = kind == .recent && window.since == nil && window.before == nil
        var selection = ConversationSelection(window: window, options: options, kind: kind, changes: changes)
        if includeUndated, let cursor = window.cursor,
           cursor.timestampMs == MessagesFormatting.milliseconds(.distantPast) {
            selection.position = .undated(beforeRowID: cursor.rowId)
        }
        if !changes.isEmpty { try await selection.seedChanges(engine) }
        var selected: [LoadedConversation] = []
        var warnings: [String] = []
        var hasMore = false
        var skippedAutomatedCount = 0
        while !hasMore && !selection.finished {
            try Task.checkCancellation()
            let candidates = try await selection.nextBatch(engine, includeUndated: includeUndated)
            warnings += candidates.warnings
            for candidate in candidates.conversations {
                if kind != .owe && selected.count == limit {
                    hasMore = true
                    break
                }
                if kind == .owe, MessagesAutomatedHandle.isAutomatedSingle(candidate) {
                    // Skipped before any history load. Past the limit this only probes for a next page:
                    // nextCursor points at the last selected item, so the next page counts those skips.
                    let owed = window.before != nil || candidate.lastSpeakerIsSelf != true
                    if owed, selected.count < limit { skippedAutomatedCount += 1 }
                    continue
                }
                let loaded = try await loadCandidate(
                    candidate, kind: kind, window: window, changes: changes[candidate.id]
                )
                warnings += loaded.warnings
                guard let entry = loaded.entry else { continue }
                if selected.count == limit {
                    hasMore = true
                    break
                }
                selected.append(entry)
            }
        }
        let nextCursor = hasMore ? selected.last.map { MessagesCursor(conversation: $0.snapshot).token } : nil
        if skippedAutomatedCount > 0 {
            let noun = skippedAutomatedCount == 1 ? "Conversation" : "Conversations"
            warnings.append("Skipped \(skippedAutomatedCount) automated 1:1 \(noun).")
        }
        return render(selected, nextCursor: nextCursor, warnings: warnings)
    }

    private func recentHistoryChanges(
        _ kind: ConversationRead, window: MessageReadWindow
    ) async throws -> [String: [String: Date]] {
        guard kind == .recent, let since = window.since else { return [:] }
        return try await engine.historyChanges(since: since, before: window.before)
    }

    private func loadCandidate(
        _ candidate: EngineConversationSnapshot, kind: ConversationRead, window: MessageReadWindow,
        changes: [String: Date]?
    ) async throws -> (entry: LoadedConversation?, warnings: [String]) {
        let owing = kind == .owe
        if owing, window.before == nil, candidate.lastSpeakerIsSelf == true { return (nil, []) }
        let request = MessageHistoryRequest(
            minTimestamp: window.since, maxTimestamp: window.before, minTurnCount: Self.defaultTurnCount,
            maxMessages: Self.defaultPageMessageCap, requiresLastSpeaker: owing,
            historyChanges: kind == .recent && window.since != nil ? .known(changes ?? [:]) : .off
        )
        let entry = try await load(candidate, request: request)
        guard owing else { return (entry, []) }
        if let error = entry.error { return (nil, [Self.warning(candidate.id, error: error)]) }
        return Self.otherPartySpokeLast(entry.messages) ? (entry, []) : (nil, [])
    }

    /// Merges changed Conversations with the native stream. A changed Conversation waits until the
    /// native frontier has passed its millisecond, so its ROWID can break ties against both sources.
    private struct ConversationSelection {
        let window: MessageReadWindow
        let options: MessagesReadOptions
        let kind: ConversationRead
        let changes: [String: [String: Date]]
        var pending: [String: EngineConversationSnapshot] = [:]
        var seen = Set<String>()
        var failedSeeds = Set<String>()
        var emitted = Set<String>()
        var position: ConversationPagePosition?
        var finished = false

        mutating func seedChanges(_ engine: any MessagesReadEngine) async throws {
            for chat in try await engine.listConversations(matchingIDs: Set(changes.keys)) {
                insert(chat)
            }
        }

        mutating func nextBatch(
            _ engine: any MessagesReadEngine, includeUndated: Bool
        ) async throws -> ConversationListingResult {
            let upper = kind == .owe ? nil : window.conversationUpperBound
            let page = try await engine.conversationPage(
                after: position, startingAt: upper, includeUndated: includeUndated
            )
            for chat in page.conversations { insert(chat) }
            let progressed = position != page.continuation
            position = page.continuation
            let frontier: Date?
            if case .dated(let rawDate) = position {
                frontier = MessagesFormatting.cocoaDate(rawDate)
            } else {
                frontier = nil
            }
            let pastSince = frontier.map { date in window.since.map { date < $0 } ?? false } ?? false
            finished = position == nil || !progressed || pastSince
            let ready = pending.values.filter { chat in
                finished || frontier.map { MessagesCursor(conversation: chat).timestampMs
                    >= MessagesFormatting.milliseconds($0) } ?? true
            }
            for chat in ready {
                pending.removeValue(forKey: chat.id)
                emitted.insert(chat.id)
            }
            let stalled = position != nil && !progressed ? ["Conversation pagination cursor did not advance."] : []
            return .init(conversations: newestFirst(Array(ready), options: options), warnings: page.warnings + stalled)
        }

        private mutating func insert(_ chat: EngineConversationSnapshot) {
            if !seen.insert(chat.id).inserted {
                guard chat.loadError == nil, !emitted.contains(chat.id), failedSeeds.remove(chat.id) != nil else {
                    return
                }
                pending.removeValue(forKey: chat.id)
            } else if chat.loadError != nil {
                failedSeeds.insert(chat.id)
            }
            if kind == .unread && !(chat.isUnread || chat.isMarkedUnread) { return }
            let change = changes[chat.id]?.values.max()
            let original = chat.timestamp.flatMap { date in
                window.before.map { date > $0 } == true ? nil : date
            }
            var candidate = chat
            if kind == .recent {
                candidate.timestamp = max(original ?? .distantPast, change ?? .distantPast)
                if original == nil && change == nil {
                    guard window.since == nil && window.before == nil else { return }
                    candidate.timestamp = nil
                }
                if let since = window.since, (candidate.timestamp ?? .distantPast) < since { return }
            }
            if window.cursor?.precedes(MessagesCursor(conversation: candidate)) == false { return }
            pending[candidate.id] = candidate
        }
    }

    static func newestFirst(
        _ conversations: [EngineConversationSnapshot], options: MessagesReadOptions
    ) -> [EngineConversationSnapshot] {
        conversations.filter { !options.noGroups || $0.type != "group" }.sorted {
            MessagesCursor(conversation: $0).precedes(MessagesCursor(conversation: $1))
        }
    }

    struct LoadedConversation {
        let snapshot: EngineConversationSnapshot
        let messages: [EngineMessageSnapshot]
        let error: ConversationInlineError?
    }

    func load(_ conversation: EngineConversationSnapshot, request: MessageHistoryRequest) async throws
        -> LoadedConversation {
        if let loadError = conversation.loadError {
            return LoadedConversation(snapshot: conversation, messages: [], error: loadError)
        }
        do {
            let messages = try await engine.listMessages(conversationId: conversation.id, request: request)
            let inRange = messages.filter {
                $0.isActive(from: request.minTimestamp, to: request.maxTimestamp,
                            includeChanges: request.historyChanges.isEnabled)
            }
            return LoadedConversation(snapshot: conversation, messages: inRange, error: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SmithError {
            let inline = ConversationInlineError(code: error.code, message: error.message)
            return LoadedConversation(snapshot: conversation, messages: [], error: inline)
        } catch {
            let inline = ConversationInlineError(code: "messages_load_failed", message: error.localizedDescription)
            return LoadedConversation(snapshot: conversation, messages: [], error: inline)
        }
    }

    private static func otherPartySpokeLast(_ messages: [EngineMessageSnapshot]) -> Bool {
        messages.filter { !$0.isAction && !$0.isRetracted }.max {
            MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1)
        }.map { !$0.isFromMe } ?? false
    }

    private func render(
        _ loaded: [LoadedConversation], nextCursor: String?, warnings: [String]
    ) -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let previews = loaded.map { entry in
            Self.preview(entry.messages, lines: Self.defaultPageMessageCap, turns: Self.defaultTurnCount)
        }
        let handles = zip(loaded, previews).flatMap { entry, preview in
            MessagesReadRendering.handles(entry.snapshot, messages: preview.groups.flatMap { $0 })
        }
        let resolved = resolveNames(handles)
        let renderer = MessagesReadRendering(names: resolved.names)
        let items = zip(loaded, previews).map { entry, preview in
            renderer.conversation(entry.snapshot, groups: preview.groups, error: entry.error,
                                  olderCursor: preview.truncated ? preview.olderCursor : nil)
        }
        return readPage(items, nextCursor: nextCursor,
                        warnings: warnings + loaded.flatMap { Self.readWarnings($0) },
                        contactsAccess: resolved.access)
    }
}

/// Deterministic Automated Sender patterns `owe` skips on one-to-one Conversations.
enum MessagesAutomatedHandle {
    /// Apple Business Handles (`urn:biz:`), 3-6 digit SMS short codes, and lettered SMS sender IDs without `@`.
    static func isAutomated(_ rawHandle: String) -> Bool {
        if rawHandle.lowercased().hasPrefix("urn:biz:") { return true }
        var digits = rawHandle.filter { $0 != " " && $0 != "-" }
        if digits.hasPrefix("+") { digits.removeFirst() }
        if (3...6).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) { return true }
        return !rawHandle.contains("@") && rawHandle.contains { $0.isASCII && $0.isLetter }
    }

    /// Only a one-to-one Conversation whose single other participant is automated; groups never match.
    static func isAutomatedSingle(_ conversation: EngineConversationSnapshot) -> Bool {
        guard conversation.type != "group" else { return false }
        let others = conversation.participants.filter { !$0.isSelf }
        guard others.count == 1 else { return false }
        return isAutomated(others[0].handle)
    }
}
