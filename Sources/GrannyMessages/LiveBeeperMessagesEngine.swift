import Foundation
import GrannyCore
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
        let created = try PlatformAPI(accountID: "granny-messages", reportErrorMessage: { message in
            FileHandle.standardError.write(Data("granny messages: \(message)\n".utf8))
        })
        platformAPI = created
        return created
    }

    /// Disposes the API unless the shared `$TMPDIR/platform-imessage` folder holds files.
    /// Reads never write there, so any files belong to another Beeper process; `dispose()` would delete them.
    func shutdown() async {
        let api: PlatformAPI? = lock.withLock {
            defer { platformAPI = nil }
            return platformAPI
        }
        guard let api else { return }
        let sharedDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("platform-imessage", isDirectory: true)
        let sharedFiles = (try? FileManager.default.contentsOfDirectory(atPath: sharedDirectory.path)) ?? []
        guard sharedFiles.isEmpty else { return }
        try? await api.dispose()
    }
}

/// Live `MessagesReadEngine` backed by `beeper/platform-imessage`. Reads only: it never calls
/// `onThreadSelected`, sends read receipts, or changes unread state.
public struct LiveBeeperMessagesEngine: MessagesReadEngine {
    private let stateDirectory: URL
    private let chatStore: SQLiteChatStore
    private let homeDirectoryURL: URL
    private let extendedHistory: Bool

    public init(
        stateDirectory: URL = Self.defaultStateDirectory(),
        chatStore: SQLiteChatStore = SQLiteChatStore(),
        homeDirectoryURL: URL = GrannyPaths.homeDirectoryURL(),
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
        GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library/Application Support/Granny/messages", isDirectory: true)
    }

    public func listConversations() async throws -> [EngineConversationSnapshot] {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        var snapshots: [EngineConversationSnapshot] = []
        var pagination: PlatformSDK.PaginationArg?
        while true {
            let page = try await api.getThreads(folderName: "normal", pagination: pagination)
            snapshots += page.items.map(Self.snapshot(thread:))
            guard page.hasMore, let cursor = page.oldestCursor else { break }
            pagination = PlatformSDK.PaginationArg(cursor: cursor, direction: .before)
        }
        if extendedHistory {
            let ids = Set(try await api.getThreadIDs())
            snapshots += try await listConversations(matchingIDs: ids.subtracting(snapshots.map(\.id)))
        }
        return snapshots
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
        return snapshots
    }

    public func storageGuid(for message: EngineMessageSnapshot) -> String {
        messageGUID(fromID: message.id)
    }

    public func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let first = try await api.getMessages(threadID: conversationId, pagination: nil)
        if extendedHistory {
            return try await history(api, firstPage: first, conversationID: conversationId)
        }
        return first.items.map { Self.snapshot(message: $0, threadId: conversationId) }
    }

    private func history(
        _ api: PlatformAPI,
        firstPage: PlatformSDK.Paginated<PlatformSDK.Message>,
        conversationID: String
    ) async throws -> [EngineMessageSnapshot] {
        var page = firstPage
        var messages: [PlatformSDK.Message] = []
        var previousDate: Int64?
        while true {
            messages += page.items
            guard page.hasMore else { break }
            guard let rawDate = page.items.compactMap({ $0.cursor.flatMap(Int64.init) }).min(),
                  previousDate.map({ rawDate < $0 }) ?? true else {
                throw GrannyError(
                    code: "messages_history_incomplete", message: "Could not continue reading Conversation history.",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            messages += try await recoverBoundary(
                api, page: page.items, rawDate: rawDate, conversationID: conversationID
            )
            previousDate = rawDate
            page = try await api.getMessages(
                threadID: conversationID,
                pagination: PlatformSDK.PaginationArg(cursor: String(rawDate), direction: .before)
            )
        }
        return messages.map { message in
            Self.snapshot(message: message, threadId: conversationID, useRawDate: true)
        }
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

        // Read the tie from the other direction to preserve multipart payloads.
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

    public func resolveAttachmentPath(
        attachmentId: String,
        srcURL: String?
    ) throws -> AttachmentPathResolution {
        if let srcURL, let url = URL(string: srcURL), url.isFileURL {
            let onDisk = FileManager.default.fileExists(atPath: url.path)
            return AttachmentPathResolution(path: onDisk ? url.path : nil, loading: !onDisk)
        }
        // Beeper serves PNGs and plugin payloads through internal asset URLs; never surface those.
        return try chatStore.resolveAttachmentLocalPath(
            attachmentGuid: attachmentId,
            homeDirectoryURL: homeDirectoryURL
        )
    }

    /// Releases the shared Beeper session; call once when the process finishes its reads.
    public static func shutdown() async {
        await BeeperPlatformSession.shared.shutdown()
    }
}

// MARK: - Beeper to engine snapshot mapping

extension LiveBeeperMessagesEngine {
    static func snapshot(thread: PlatformSDK.Thread) -> EngineConversationSnapshot {
        let latest = thread.messages.items.max { $0.timestamp < $1.timestamp }
        return EngineConversationSnapshot(
            id: thread.id,
            rowId: stableRowId(thread.id),
            type: thread.type.rawValue,
            title: thread.title,
            timestamp: thread.timestamp.map(date(milliseconds:)),
            isUnread: thread.isUnread,
            unreadCount: thread.unreadCount ?? 0,
            // Beeper mirrors `isUnread` into `isMarkedUnread`, so it carries no extra signal here.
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

    /// Beeper does not expose SQLite row IDs; a stable FNV-1a hash of the ID breaks timestamp ties.
    static func stableRowId(_ identifier: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in identifier.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Int64(bitPattern: hash & UInt64(Int64.max))
    }
}
