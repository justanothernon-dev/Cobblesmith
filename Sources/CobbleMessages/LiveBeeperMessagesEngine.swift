import Darwin
import Foundation
import SmithCore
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
    private var watcherActive = false
    private var errorObserver: (@Sendable (String) -> Void)?

    private var writeObserver: (@Sendable (String) -> Void)?

    func setWriteObserver(_ observer: (@Sendable (String) -> Void)?) {
        lock.withLock { writeObserver = observer }
    }

    func setErrorObserver(_ observer: (@Sendable (String) -> Void)?) {
        lock.withLock { errorObserver = observer }
    }

    func setWatcherActive(_ active: Bool) {
        lock.withLock { watcherActive = active }
    }

    func api(stateDirectory: URL) throws -> PlatformAPI {
        lock.lock()
        defer { lock.unlock() }
        if let platformAPI {
            return platformAPI
        }
        if !bootstrapped {
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            // Options bootstrap configures hashing off, so thread IDs and Handles stay raw.
            IMessageHost.bootstrapWithOptions(
                dataDirPath: stateDirectory.path,
                verbose: false,
                useSecondaryInstance: false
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
        let shouldStop = lock.withLock { () -> Bool in
            errorObserver = nil
            defer { watcherActive = false }
            return watcherActive
        }
        if shouldStop {
            await IMessageHost.stopEventWatching()
        }
    }
}

/// Live `MessagesReadEngine` backed by `beeper/platform-imessage`. Reads only: it never calls
/// `onThreadSelected`, sends read receipts, or changes unread state.
public struct LiveBeeperMessagesEngine: MessagesReadEngine {
    let stateDirectory: URL
    let chatStore: SQLiteChatStore
    let homeDirectoryURL: URL
    let extendedHistory: Bool

    public init(
        stateDirectory: URL = Self.defaultStateDirectory(),
        chatStore: SQLiteChatStore = SQLiteChatStore(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        extendedHistory: Bool = false
    ) {
        self.stateDirectory = stateDirectory
        self.chatStore = chatStore
        self.homeDirectoryURL = homeDirectoryURL
        self.extendedHistory = extendedHistory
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
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        var snapshots: [EngineConversationSnapshot] = []
        var seen = Set<String>()
        var warnings: [String] = []
        var pagination: PlatformSDK.PaginationArg?
        while true {
            do {
                let page = try await api.getThreads(folderName: "normal", pagination: pagination)
                for thread in page.items where seen.insert(thread.id).inserted {
                    snapshots.append(Self.snapshot(thread: thread))
                }
                guard page.hasMore, let cursor = page.oldestCursor else { break }
                if let rawDate = Int64(cursor) {
                    do {
                        let tied = try chatStore.conversationGuids(atLatestRawDate: rawDate)
                        let missing = Set(tied).subtracting(seen)
                        if !missing.isEmpty {
                            let recovered = try await listConversations(matchingIDs: missing)
                            for item in recovered where seen.insert(item.id).inserted { snapshots.append(item) }
                        }
                    } catch {
                        warnings.append("Boundary tie recovery failed: \(error.localizedDescription)")
                    }
                }
                pagination = PlatformSDK.PaginationArg(cursor: cursor, direction: .before)
            } catch {
                if snapshots.isEmpty { throw mapReadDatabaseError(error) }
                warnings.append("Conversation pagination stopped early: \(error.localizedDescription)")
                break
            }
        }
        let enriched = enrichConversations(snapshots, warnings: &warnings)
        return ConversationListingResult(conversations: enriched, warnings: warnings)
    }

    private func mapReadDatabaseError(_ error: any Error) -> any Error {
        if let smithError = error as? SmithError { return smithError }
        do {
            _ = try chatStore.isQueryOnlyEnabled()
            return error
        } catch let permission as SmithError where permission.exitCode == .permissionOrGuardBlocked {
            return permission
        } catch {
            return error
        }
    }

    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        guard !ids.isEmpty else { return [] }
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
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
        var metadataWarnings: [String] = []
        let enriched = enrichConversations(snapshots, warnings: &metadataWarnings)
        if let firstWarning = metadataWarnings.first {
            return enriched.map { snap in
                guard snap.loadError == nil else { return snap }
                let inline = ConversationInlineError(code: "messages_metadata_failed", message: firstWarning)
                return EngineConversationSnapshot(
                    id: snap.id, rowId: snap.rowId, type: snap.type, title: snap.title, timestamp: snap.timestamp,
                    isUnread: snap.isUnread, unreadCount: snap.unreadCount, isMarkedUnread: snap.isMarkedUnread,
                    lastActivityIsReactionOnly: snap.lastActivityIsReactionOnly, participants: snap.participants,
                    loadError: inline
                )
            }
        }
        return enriched
    }

    public func storageGuid(for message: EngineMessageSnapshot) -> String {
        messageGUID(fromID: message.id)
    }
    public func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        if extendedHistory {
            return try await fetchBoundedMessages(
                conversationId: conversationId,
                request: MessageHistoryRequest()
            )
        }
        return try await fetchBoundedMessages(
            conversationId: conversationId,
            request: MessageHistoryRequest(minTurnCount: MessagesReadService.defaultTurnCount)
        )
    }

    public func resolveAttachmentPath(
        attachmentId: String,
        srcURL: String?
    ) throws -> AttachmentPathResolution {
        if let srcURL, let url = URL(string: srcURL), url.isFileURL {
            let path = URL(fileURLWithPath: url.path).standardizedFileURL.path
            let onDisk = FileManager.default.fileExists(atPath: path)
            return AttachmentPathResolution(path: onDisk ? path : nil, loading: !onDisk)
        }
        // Beeper serves PNGs and plugin payloads through internal asset URLs; never surface those.
        let result = try chatStore.resolveAttachmentLocalPath(
            attachmentGuid: attachmentId,
            homeDirectoryURL: homeDirectoryURL
        )
        guard let path = result.path else { return result }
        return AttachmentPathResolution(path: URL(fileURLWithPath: path).standardizedFileURL.path,
                                        loading: result.loading)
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
                lastActivityIsReactionOnly: meta.isReactionOnly,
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
            return EngineMessageSnapshot(
                id: msg.id,
                rowId: realRowId,
                threadId: msg.threadId,
                timestamp: msg.timestamp,
                editedTimestamp: msg.editedTimestamp,
                senderHandle: msg.senderHandle,
                isFromMe: msg.isFromMe,
                text: msg.text,
                attachments: msg.attachments,
                reactions: msg.reactions,
                linkedMessageId: msg.linkedMessageId,
                isDeleted: msg.isDeleted,
                isAction: msg.isAction,
                decodeError: msg.decodeError
            )
        }
    }

    static func snapshot(thread: PlatformSDK.Thread) -> EngineConversationSnapshot {
        let latest = thread.messages.items.max { $0.timestamp < $1.timestamp }
        return EngineConversationSnapshot(
            id: thread.id,
            rowId: stableRowId(thread.id),
            type: thread.type.rawValue,
            title: MessagesReadRendering.nonEmptyTitle(thread.title),
            timestamp: thread.timestamp.map(date(milliseconds:)),
            isUnread: thread.isUnread,
            unreadCount: thread.unreadCount ?? 0,
            isMarkedUnread: false,
            lastActivityIsReactionOnly: latest.map(isReaction) ?? false,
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
            linkedMessageId: message.linkedMessageID,
            isDeleted: message.isDeleted ?? false,
            isAction: (message.isAction ?? false) || message.action != nil
        )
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

    private static func isReaction(_ message: PlatformSDK.Message) -> Bool {
        switch message.action {
        case .messageReactionCreated, .messageReactionDeleted:
            return true
        default:
            return false
        }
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
