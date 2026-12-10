import Darwin
import Foundation
import SmithCore
import SmithIdentity
import IMessage
import PlatformSDK

/// Owns the single process-wide Beeper `PlatformAPI` (Beeper allows one per process).
/// `PlatformAPI` is not `Sendable`; every access goes through `lock`, and callers use it only from
/// nonisolated async code, so no actor boundary is crossed.
final class BeeperPlatformSession: @unchecked Sendable {
    static let shared = BeeperPlatformSession()

    private let lock = NSLock()
    private var platformAPI: PlatformAPI?
    private var bootstrapped = false
    private var errorObserver: (@Sendable (String) -> Void)?

    private var writeObserver: (@Sendable (String) -> Void)?

    func setWriteObserver(_ observer: (@Sendable (String) -> Void)?) {
        lock.withLock { writeObserver = observer }
    }

    func setErrorObserver(_ observer: (@Sendable (String) -> Void)?) {
        lock.withLock { errorObserver = observer }
    }

    func api(stateDirectory: URL) throws -> PlatformAPI {
        lock.lock()
        defer { lock.unlock() }
        if let platformAPI {
            return platformAPI
        }
        if !bootstrapped {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            // Options bootstrap configures hashing off, so thread IDs and Handles stay raw. Every UI write
            // runs on Beeper's hidden secondary Messages instance, never the user's own window.
            IMessageHost.bootstrapWithOptions(
                dataDirPath: stateDirectory.path,
                verbose: false,
                useSecondaryInstance: true
            )
            bootstrapped = true
        }
        let created = try PlatformAPI(accountID: "cobble-messages", reportErrorMessage: { [weak self] message in
            let watcherReport = message.hasPrefix("imsg event watcher")
            // A stopped generation can finish unwinding after the next watcher subscribes.
            if watcherReport && Task.isCancelled { return }
            let observer = self?.lock.withLock {
                watcherReport ? self?.errorObserver : self?.writeObserver
            }
            if let observer {
                observer(message)
            } else {
                FileHandle.standardError.write(Data("cobble messages: \(message)\n".utf8))
            }
        })
        platformAPI = created
        return created
    }

    /// Stops any active watcher without calling `PlatformAPI.dispose()`, which unconditionally removes
    /// `$TMPDIR/platform-imessage` and could race with another Beeper process's temporary attachments.
    func shutdown() async {
        lock.withLock { errorObserver = nil }
        if IMessageHost.isEventWatching {
            await IMessageHost.stopEventWatching()
        }
    }
}

/// Live `MessagesReadEngine` backed by `beeper/platform-imessage`. Reads only: it never calls
/// `onThreadSelected`, sends read receipts, or changes unread state.
public struct LiveBeeperMessagesEngine: MessagesReadEngine {
    let stateDirectory: URL
    let chatStore: SQLiteChatStore
    let contactResolver: ContactResolver

    public init(
        stateDirectory: URL = Self.defaultStateDirectory(),
        chatStore: SQLiteChatStore = SQLiteChatStore(),
        contactResolver: ContactResolver = ContactResolver()
    ) {
        self.stateDirectory = stateDirectory
        self.chatStore = chatStore
        self.contactResolver = contactResolver
    }

    public static func defaultStateDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library/Application Support/Cobblesmith/messages", isDirectory: true)
    }

    public func listConversations() async throws -> [EngineConversationSnapshot] {
        try await listConversationsWithWarnings().conversations
    }

    public func listConversationsWithWarnings() async throws -> ConversationListingResult {
        var snapshots: [EngineConversationSnapshot] = []
        var warnings: [String] = []
        var continuation: ConversationPagePosition?
        repeat {
            let page = try await conversationPage(after: continuation, startingAt: nil, includeUndated: true)
            snapshots += page.conversations
            warnings += page.warnings
            continuation = page.continuation
        } while continuation != nil
        return ConversationListingResult(conversations: snapshots, warnings: warnings)
    }

    /// Releases the shared Beeper session; call once when the process finishes its reads.
    public static func shutdown() async {
        await BeeperPlatformSession.shared.shutdown()
    }
}

// MARK: - Beeper to engine snapshot mapping

extension LiveBeeperMessagesEngine {
    func enrichConversations(
        _ snapshots: [EngineConversationSnapshot],
        warnings: inout [String]
    ) -> [EngineConversationSnapshot] {
        let validIds = snapshots.filter { $0.loadError == nil }.map(\.id)
        guard !validIds.isEmpty else { return snapshots }
        let metadata: [String: ChatUnreadMetadata]
        do {
            metadata = try chatStore.chatMetadata(guids: validIds)
        } catch {
            warnings.append("Conversation metadata lookup failed: \(error.localizedDescription)")
            return snapshots
        }
        return snapshots.map { snap in
            guard snap.loadError == nil, let meta = metadata[snap.id] else { return snap }
            return EngineConversationSnapshot(
                id: snap.id,
                rowId: meta.rowId,
                type: snap.type,
                title: snap.title,
                timestamp: snap.timestamp,
                isUnread: snap.isUnread || meta.isUnread,
                unreadCount: snap.unreadCount,
                isMarkedUnread: meta.isMarkedUnread,
                participants: snap.participants,
                loadError: snap.loadError,
                lastSpeakerIsSelf: meta.lastSpeakerIsSelf
            )
        }
    }

    func enrichMessages(_ messages: [EngineMessageSnapshot]) throws -> [EngineMessageSnapshot] {
        guard !messages.isEmpty else { return messages }
        let rowIds = try chatStore.messageRowIds(guids: messages.map(\.id))
        return messages.map { msg in
            let bare = messageGUID(fromID: msg.id)
            guard let realRowId = rowIds[bare] else { return msg }
            return withRealRowId(msg, rowId: realRowId)
        }
    }

    func withRealRowId(
        _ msg: EngineMessageSnapshot, rowId: Int64, threadId: String? = nil
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: msg.id, rowId: rowId, threadId: threadId ?? msg.threadId, timestamp: msg.timestamp,
            editedTimestamp: msg.editedTimestamp, senderHandle: msg.senderHandle, isFromMe: msg.isFromMe,
            text: msg.text, attachments: msg.attachments, reactions: msg.reactions,
            links: msg.links, buttons: msg.buttons,
            linkedMessageId: msg.linkedMessageId, isDeleted: msg.isDeleted, isAction: msg.isAction,
            decodeError: msg.decodeError, isErrored: msg.isErrored, sendStatus: msg.sendStatus
        )
    }

    static func snapshot(thread: PlatformSDK.Thread) -> EngineConversationSnapshot {
        return EngineConversationSnapshot(
            id: thread.id,
            rowId: stableRowId(thread.id),
            type: thread.type.rawValue,
            title: MessagesReadRendering.nonEmptyTitle(thread.title),
            timestamp: thread.timestamp.map(date(milliseconds:)),
            isUnread: thread.isUnread,
            unreadCount: thread.unreadCount ?? 0,
            isMarkedUnread: false,
            participants: thread.participants.items.map {
                EngineParticipantSnapshot(handle: $0.user.id, isSelf: $0.user.isSelf ?? false)
            }
        )
    }

    static func snapshot(
        message: PlatformSDK.Message, threadId: String, useRawDate: Bool = false
    ) -> EngineMessageSnapshot {
        let rawDate = useRawDate ? message.cursor.flatMap(Int64.init) : nil
        return EngineMessageSnapshot(
            id: message.id,
            rowId: stableRowId(message.id),
            threadId: message.threadID ?? threadId,
            timestamp: rawDate.map(MessagesFormatting.cocoaDate) ?? date(milliseconds: message.timestamp),
            editedTimestamp: message.editedTimestamp.map(date(milliseconds:)),
            senderHandle: message.senderID,
            isFromMe: message.isSender ?? false,
            text: message.text.flatMap { $0.isEmpty ? nil : $0 },
            attachments: (message.attachments ?? []).map(snapshot(attachment:)),
            reactions: (message.reactions ?? []).map {
                EngineReactionSnapshot(
                    reactionKey: $0.reactionKey,
                    participantHandle: $0.participantID,
                    isEmoji: $0.emoji ?? false
                )
            },
            links: (message.links ?? []).map { MessageLinkItem(url: $0.url, title: $0.title) },
            buttons: (message.buttons ?? []).compactMap { button in
                guard let url = URL(string: button.linkURL), let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https", url.host != nil else { return nil }
                return MessageButtonItem(label: button.label, url: button.linkURL)
            },
            linkedMessageId: message.linkedMessageID,
            isDeleted: message.isDeleted ?? false,
            isAction: (message.isAction ?? false) || message.action != nil,
            isErrored: message.isErrored ?? false,
            sendStatus: sendStatus(message)
        )
    }

    static func sendStatus(_ message: PlatformSDK.Message) -> EngineSendStatus {
        switch message.sendStatus?.status {
        case .failPermanent, .failRetriable: .failed
        case .pending: .pending
        case .success: .settled
        case nil: message.isSender == true && message.isErrored == nil ? .indeterminate : .settled
        }
    }

    static func snapshot(attachment: PlatformSDK.Attachment) -> EngineAttachmentSnapshot {
        EngineAttachmentSnapshot(
            id: attachment.id,
            type: attachment.type.rawValue,
            srcURL: attachment.srcURL,
            mimeType: attachment.mimeType,
            fileName: attachment.fileName,
            fileSize: attachment.fileSize,
            isVoiceNote: attachment.isVoiceNote ?? false,
            isLoading: attachment.loading ?? false
        )
    }

    private static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    /// Fallback tie-breaker when a synthetic/fixture row is absent from `chat.db`.
    static func stableRowId(_ identifier: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in identifier.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Int64(bitPattern: hash & UInt64(Int64.max))
    }
}

// MARK: - Conversation pages and targeted lookup

extension LiveBeeperMessagesEngine {
    public func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult {
        do {
            let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
            if case .undated(let rowID) = position {
                return try await undatedPage(api, beforeRowID: rowID)
            }
            let rawCursor: Int64?
            if case .dated(let rawDate) = position {
                rawCursor = rawDate
            } else {
                rawCursor = upper.map {
                    let raw = MessagesFormatting.cocoaNanoseconds($0, rounding: .up)
                    return raw == Int64.max ? raw : raw + 1
                }
            }
            return try await datedPage(api, beforeRawDate: rawCursor, includeUndated: includeUndated)
        } catch {
            throw chatStore.mapDatabaseError(error)
        }
    }

    private func datedPage(
        _ api: PlatformAPI, beforeRawDate: Int64?, includeUndated: Bool
    ) async throws -> ConversationListingResult {
        let page = try await api.getThreads(
            folderName: "normal", pagination: beforeRawDate.map { .init(cursor: String($0), direction: .before) }
        )
        var dated = page.items.filter { $0.timestamp != nil }.map(Self.snapshot(thread:))
        var warnings: [String] = []
        var continuation: ConversationPagePosition? = includeUndated ? .undated(beforeRowID: nil) : nil
        if page.hasMore, let rawDate = page.oldestCursor.flatMap(Int64.init) {
            let lower = rawDate / 1_000_000 * 1_000_000
            let ids = try chatStore.conversationGuids(atLatestRawDate: rawDate, through: lower)
            dated += await fetchThreads(api: api, matchingIDs: Set(ids).subtracting(dated.map(\.id)))
            if beforeRawDate.map({ lower < $0 }) ?? true {
                continuation = .dated(beforeRawDate: lower)
            } else {
                warnings.append("Conversation pagination stopped at a non-advancing cursor.")
            }
        }
        return .init(conversations: enrichConversations(dated, warnings: &warnings), warnings: warnings,
                     continuation: continuation)
    }

    private func undatedPage(_ api: PlatformAPI, beforeRowID: Int64?) async throws -> ConversationListingResult {
        let limit = 25
        let rows = try chatStore.undatedConversationIDs(beforeRowID: beforeRowID, limit: limit)
        let snapshots = await fetchThreads(api: api, matchingIDs: Set(rows.map(\.id)))
        var warnings: [String] = []
        return .init(conversations: enrichConversations(snapshots, warnings: &warnings), warnings: warnings,
                     continuation: rows.count == limit ? .undated(beforeRowID: rows.last?.rowID) : nil)
    }

    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        guard !ids.isEmpty else { return [] }
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let snapshots = await fetchThreads(api: api, matchingIDs: ids)
        var warnings: [String] = []
        return enrichConversations(snapshots, warnings: &warnings)
    }

    public func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        guard try await !api.lookupExistingThreadGUIDs(guids: [identifier]).isEmpty else { return nil }
        let snapshots = await fetchThreads(api: api, matchingIDs: [identifier])
        return snapshots.first
    }
}
