import Foundation
import SmithCore

extension MessagesReadService {
    static let defaultListLimit = 15

    /// Newest Conversations first, by activity inside the window, after every filter. Bare `list` returns 15.
    ///
    /// Without `--before`, the native Beeper page order already equals in-window activity; changed Messages
    /// (edits, retractions) inside a `--since` window advance their Conversation too. With `--before`, a
    /// Conversation's newest Message can sit past the bound, so one read-only `chat.db` query keys every
    /// Conversation by its latest original Message inside the window before paging.
    public func list(
        _ options: MessagesListOptions = MessagesListOptions()
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let limit = try Self.bounded(options.limit ?? Self.defaultListLimit, flag: "--limit", max: Self.maxListLimit)
        let window = try MessageReadWindow(
            since: options.since, before: options.before, cursor: options.cursor, now: now()
        )
        let members = try await options.with.asyncMap { try await memberConversationIDs($0) }
        let filter = ConversationFilter(options: options, members: members)
        var changes: [String: [String: Date]] = [:]
        if let since = window.since {
            changes = try await engine.historyChanges(since: since, before: window.before)
            if let members { changes = changes.filter { members.contains($0.key) } }
        }
        let source = try await conversationSource(window: window, filter: filter, changes: changes)
        let page = try await collect(from: source, owe: options.owe, limit: limit, window: window, changes: changes)
        return try render(page.selected, hasMore: page.hasMore, warnings: page.warnings)
    }

    private func conversationSource(
        window: MessageReadWindow, filter: ConversationFilter, changes: [String: [String: Date]]
    ) async throws -> any ConversationSource {
        if let before = window.before {
            return try await KeyedConversationSource(
                engine: engine, window: window, before: before, filter: filter, changes: changes
            )
        }
        var native = NativeConversationSource(window: window, filter: filter, changes: changes)
        if filter.includeUndated, let cursor = window.cursor,
           cursor.timestampMs == MessagesFormatting.milliseconds(.distantPast) {
            native.position = .undated(beforeRowID: cursor.rowId)
        }
        if !changes.isEmpty { try await native.seedChanges(engine) }
        return native
    }

    /// Fills one page, probing one result past the limit so `nextCursor` never points at an empty page.
    private func collect(
        from initial: any ConversationSource, owe: Bool, limit: Int, window: MessageReadWindow,
        changes: [String: [String: Date]]
    ) async throws -> CollectedPage {
        var source = initial
        var selected: [LoadedConversation] = []
        var warnings: [String] = []
        var hasMore = false
        var skipped = 0
        var trailingSkipped = 0
        while !hasMore && !source.finished {
            try Task.checkCancellation()
            let candidates = try await source.nextBatch(engine)
            warnings += candidates.warnings
            for candidate in candidates.conversations {
                if !owe && selected.count == limit {
                    hasMore = true
                    break
                }
                if owe, MessagesAutomatedHandle.isAutomatedSingle(candidate) {
                    // Skipped before any history load. Skips past a full page belong to the next page when another
                    // result exists, otherwise to this final page.
                    if window.before != nil || candidate.lastSpeakerIsSelf != true {
                        if selected.count < limit { skipped += 1 } else { trailingSkipped += 1 }
                    }
                    continue
                }
                let loaded = try await loadCandidate(
                    candidate, owe: owe, window: window, changes: changes[candidate.id]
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
        if !hasMore { skipped += trailingSkipped }
        if skipped > 0 {
            let noun = skipped == 1 ? "Conversation" : "Conversations"
            warnings.append("Skipped \(skipped) automated 1:1 \(noun).")
        }
        return CollectedPage(selected: selected, hasMore: hasMore, warnings: warnings)
    }

    private struct CollectedPage {
        let selected: [LoadedConversation]
        let hasMore: Bool
        let warnings: [String]
    }

    private func loadCandidate(
        _ candidate: EngineConversationSnapshot, owe: Bool, window: MessageReadWindow, changes: [String: Date]?
    ) async throws -> (entry: LoadedConversation?, warnings: [String]) {
        if owe, window.before == nil, candidate.lastSpeakerIsSelf == true { return (nil, []) }
        let request = MessageHistoryRequest(
            minTimestamp: window.since, maxTimestamp: window.before, minTurnCount: Self.defaultTurnCount,
            maxMessages: Self.defaultPageMessageCap, requiresLastSpeaker: owe,
            historyChanges: window.since != nil ? .known(changes ?? [:]) : .off
        )
        let entry = try await load(candidate, request: request)
        guard owe else { return (entry, []) }
        if let error = entry.error { return (nil, [Self.warning(candidate.id, error: error)]) }
        return Self.otherPartySpokeLast(entry.messages, window: window) ? (entry, []) : (nil, [])
    }

    /// The cheap per-Conversation predicates applied before any history load.
    struct ConversationFilter {
        let unread: Bool
        let noGroups: Bool
        let members: Set<String>?
        /// Undated Conversations close an unwindowed, unfiltered-by-person enumeration.
        let includeUndated: Bool

        init(options: MessagesListOptions, members: Set<String>?) {
            unread = options.unread
            noGroups = options.noGroups
            self.members = members
            includeUndated = options.since == nil && options.before == nil
        }

        func admits(_ chat: EngineConversationSnapshot) -> Bool {
            if unread && !(chat.isUnread || chat.isMarkedUnread) { return false }
            if noGroups && chat.type == "group" { return false }
            if let members, !members.contains(chat.id) { return false }
            return true
        }
    }

    /// One batch of candidates newest first; `finished` once the source can produce no more.
    protocol ConversationSource {
        var finished: Bool { get }
        mutating func nextBatch(_ engine: any MessagesReadEngine) async throws -> ConversationListingResult
    }

    /// Conversations keyed by their latest original Message inside `[since, before)` (merged with in-window
    /// changes), sorted and paged before any Beeper hydration, then fetched in small batches.
    struct KeyedConversationSource: ConversationSource {
        static let batchSize = 25
        private var queue: [ConversationActivity]
        var finished: Bool { queue.isEmpty }

        init(
            engine: any MessagesReadEngine, window: MessageReadWindow, before: Date, filter: ConversationFilter,
            changes: [String: [String: Date]]
        ) async throws {
            var keyed: [String: ConversationActivity] = [:]
            for activity in try await engine.windowActivity(since: window.since, before: before) {
                keyed[activity.id] = activity
            }
            var changeOnly: [String: Date] = [:]
            for (id, guids) in changes {
                guard let change = guids.values.max() else { continue }
                if let current = keyed[id] {
                    if change > current.latest {
                        keyed[id] = ConversationActivity(id: id, rowId: current.rowId, latest: change)
                    }
                } else {
                    changeOnly[id] = change
                }
            }
            // A Conversation with only an edit or retraction in the window needs its real row ID before sorting:
            // the page cursor carries that ID, so a placeholder would sort it after the cursor and repeat it forever.
            if !changeOnly.isEmpty {
                for chat in try await engine.listConversations(matchingIDs: Set(changeOnly.keys)) {
                    guard let change = changeOnly[chat.id] else { continue }
                    keyed[chat.id] = ConversationActivity(id: chat.id, rowId: chat.rowId, latest: change)
                }
            }
            queue = keyed.values.filter { activity in
                // Defends against a store whose date encoding rounds an earlier row onto the lower bound.
                if let since = window.since, activity.latest < since { return false }
                if let members = filter.members, !members.contains(activity.id) { return false }
                let key = MessagesCursor(timestampMs: MessagesFormatting.milliseconds(activity.latest),
                                         rowId: activity.rowId)
                return window.cursor?.precedes(key) ?? true
            }.sorted {
                MessagesCursor(timestampMs: MessagesFormatting.milliseconds($0.latest), rowId: $0.rowId)
                    .precedes(MessagesCursor(timestampMs: MessagesFormatting.milliseconds($1.latest), rowId: $1.rowId))
            }
            self.filter = filter
        }

        private let filter: ConversationFilter

        mutating func nextBatch(_ engine: any MessagesReadEngine) async throws -> ConversationListingResult {
            let batch = Array(queue.prefix(Self.batchSize))
            queue.removeFirst(batch.count)
            let byID = Dictionary(batch.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let fetched = try await engine.listConversations(matchingIDs: Set(byID.keys))
            var hydrated: [EngineConversationSnapshot] = []
            for var chat in fetched where filter.admits(chat) || chat.loadError != nil {
                guard let activity = byID[chat.id] else { continue }
                chat.timestamp = activity.latest
                hydrated.append(chat)
            }
            return .init(conversations: MessagesReadService.newestFirst(hydrated), warnings: [])
        }
    }

    /// Merges changed Conversations with the native stream. A changed Conversation waits until the
    /// native frontier has passed its millisecond, so its ROWID can break ties against both sources.
    struct NativeConversationSource: ConversationSource {
        let window: MessageReadWindow
        let filter: ConversationFilter
        let changes: [String: [String: Date]]
        var pending: [String: EngineConversationSnapshot] = [:]
        var seen = Set<String>()
        var failedSeeds = Set<String>()
        var emitted = Set<String>()
        var position: ConversationPagePosition?
        var finished = false

        init(window: MessageReadWindow, filter: ConversationFilter, changes: [String: [String: Date]]) {
            self.window = window
            self.filter = filter
            self.changes = changes
        }

        mutating func seedChanges(_ engine: any MessagesReadEngine) async throws {
            for chat in try await engine.listConversations(matchingIDs: Set(changes.keys)) {
                insert(chat)
            }
        }

        mutating func nextBatch(_ engine: any MessagesReadEngine) async throws -> ConversationListingResult {
            let upper = window.conversationUpperBound
            let page = try await engine.conversationPage(
                after: position, startingAt: upper, includeUndated: filter.includeUndated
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
            return .init(conversations: MessagesReadService.newestFirst(Array(ready)),
                         warnings: page.warnings + stalled)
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
            if chat.loadError == nil && !filter.admits(chat) { return }
            if chat.loadError != nil, let members = filter.members, !members.contains(chat.id) { return }
            let change = changes[chat.id]?.values.max()
            var candidate = chat
            candidate.timestamp = max(chat.timestamp ?? .distantPast, change ?? .distantPast)
            if chat.timestamp == nil && change == nil {
                guard filter.includeUndated else { return }
                candidate.timestamp = nil
            }
            if let since = window.since, (candidate.timestamp ?? .distantPast) < since { return }
            if window.cursor?.precedes(MessagesCursor(conversation: candidate)) == false { return }
            pending[candidate.id] = candidate
        }
    }

    static func newestFirst(_ conversations: [EngineConversationSnapshot]) -> [EngineConversationSnapshot] {
        conversations.sorted { MessagesCursor(conversation: $0).precedes(MessagesCursor(conversation: $1)) }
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

    /// Decided by original Messages inside the window only: an edit or retraction cannot create a debt.
    private static func otherPartySpokeLast(_ messages: [EngineMessageSnapshot], window: MessageReadWindow) -> Bool {
        messages.filter {
            !$0.isAction && !$0.isRetracted && $0.isActive(from: window.since, to: window.before, includeChanges: false)
        }.max {
            MessagesFormatting.MessageSortKey($0) < MessagesFormatting.MessageSortKey($1)
        }.map { !$0.isFromMe } ?? false
    }

    /// Renders the page, keeping whole Conversations inside the byte budget; a clipped page continues after the
    /// last kept Conversation.
    private func render(
        _ loaded: [LoadedConversation], hasMore: Bool, warnings: [String]
    ) throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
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
                                  clipped: preview.truncated, olderCursor: preview.olderCursor)
        }
        let kept = try Self.fitting(items, budget: byteBudget)
        let more = hasMore || kept.count < items.count
        let last = loaded.prefix(kept.count).last
        let nextCursor = more ? last.map { MessagesCursor(conversation: $0.snapshot).token } : nil
        return readPage(Array(kept), nextCursor: nextCursor,
                        warnings: warnings + loaded.prefix(kept.count).flatMap { Self.readWarnings($0) },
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
