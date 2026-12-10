import Darwin
import Foundation
@testable import CobbleMessages
import PlatformSDK
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Messages reviewer defect regressions")
struct MessagesReviewerFixTests {
    @Test("Secondary journal refuses symlinked state directories")
    func secondaryJournalRefusesSymlinkStateDir() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-sym-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let realDir = root.appendingPathComponent("real", isDirectory: true)
        let linkDir = root.appendingPathComponent("link", isDirectory: false)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = MessagesSecondaryProbe(
            messagesProcesses: { [] },
            process: { _ in nil },
            startTime: { _ in nil },
            holders: { _ in [] },
            signal: { _, _ in 0 },
            isScreenLocked: { false },
            now: Date.init,
            currentPID: getpid(),
            currentUID: getuid(),
            lockDirectory: realDir,
            stateDirectory: linkDir
        )
        let tracker = MessagesSecondaryTracker(probe: probe)
        #expect(throws: Error.self) {
            try tracker.persist(SecondaryMessagesIdentity(pid: 99999, startTime: 100))
        }
        #expect(tracker.journals().isEmpty)
    }

    @Test("Healthy dated snapshot replaces failed edit-seeded snapshot in recent")
    func healthyDatedSnapshotReplacesFailedEditSeed() async throws {
        let chatID = "iMessage;-;peer@example.invalid"
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        let recent = now.addingTimeInterval(-60)
        let failed = EngineConversationSnapshot(
            id: chatID,
            loadError: ConversationInlineError(code: "messages_load_failed", message: "transient")
        )
        let healthy = EngineConversationSnapshot(
            id: chatID,
            type: "single",
            timestamp: recent,
            participants: [.init(handle: "peer@example.invalid")]
        )
        let message = EngineMessageSnapshot(
            id: "m-1", rowId: 1, threadId: chatID, timestamp: recent,
            senderHandle: "peer@example.invalid", isFromMe: false, text: "Edited hello"
        )
        let engine = EditSeedRecoveryEngine(
            seeded: [failed],
            paged: [healthy],
            changes: [chatID: ["m-1": recent]],
            messages: [chatID: [message]]
        )
        let service = MessagesReadService(
            engine: engine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
        let page = try await service.recent(.init(since: "1h"))
        #expect(page.results.count == 1)
        #expect(page.results.first?.id == chatID)
        #expect(page.results.first?.error == nil)
        #expect(page.results.first?.turns.first?.messages.first?.text == "Edited hello")

        // When the healthy dated snapshot sorts before --cursor, the stale failed seed must be dropped too.
        let cursor = MessagesCursor(conversation: healthy).token
        let afterCursor = try await service.recent(.init(since: "1h", cursor: cursor))
        #expect(afterCursor.results.isEmpty)
    }

    @Test("Write target resolution fails closed when a candidate Conversation failed to load")
    func writeTargetFailsClosedOnCandidateLoadError() async throws {
        let good = EngineConversationSnapshot(
            id: "iMessage;-;peer@example.invalid",
            participants: [.init(handle: "peer@example.invalid")]
        )
        let broken = EngineConversationSnapshot(
            id: "SMS;-;peer@example.invalid",
            loadError: ConversationInlineError(code: "messages_load_failed", message: "corrupt")
        )
        let readEngine = FixtureMessagesReadEngine(conversations: [good, broken])
        let writeEngine = FixtureMessagesWriteEngine()
        let service = MessagesWriteService(
            writeEngine: writeEngine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )
        let error = await #expect(throws: SmithError.self) {
            _ = try await service.send(.init(target: "peer@example.invalid", texts: ["hi"]))
        }
        #expect(error?.code == "messages_load_failed")
        #expect(error?.exitCode == SmithExitCode.runtimeOrUncertainFailure)
        #expect(writeEngine.actionLog.isEmpty)

        // In batch writes, a pre-dispatch candidate load error must stay status: "failed", retrySafe: true.
        let batch = try await service.mute(.init(targets: ["peer@example.invalid"]))
        #expect(batch.results.first?.status == "failed")
        #expect(batch.results.first?.retrySafe == true)
        #expect(writeEngine.actionLog.isEmpty)
    }

    @Test("Sticker reaction and literal frame emoji stay distinct reaction groups")
    func stickerAndLiteralFrameEmojiDoNotMerge() {
        let reactions = [
            EngineReactionSnapshot(reactionKey: "sticker", participantHandle: "+12025550101", isEmoji: false),
            EngineReactionSnapshot(reactionKey: "🖼️", participantHandle: "+12025550102", isEmoji: true)
        ]
        let groups = MessagesReadRendering.groupReactions(reactions, names: [:])
        #expect(groups.count == 2)
        #expect(groups[0] == MessageReactionGroup(count: 1, emoji: "🖼️", senders: ["+12025550101"]))
        #expect(groups[1] == MessageReactionGroup(count: 1, emoji: "🖼️", senders: ["+12025550102"]))
    }

    @Test("Watch reaction ID parser rejects accented text and non-handle prefixes")
    func watchReactionIDRejectsNonEmojiAndNonHandle() async {
        #expect(LiveBeeperMessagesWatchEngine.reaction(fromID: "+12025550101é") == nil)
        #expect(LiveBeeperMessagesWatchEngine.reaction(fromID: "not-a-handle🔥") == nil)
        let valid = LiveBeeperMessagesWatchEngine.reaction(fromID: "+12025550101🔥")
        #expect(valid?.participantHandle == "+12025550101")
        #expect(valid?.reactionKey == "🔥" && valid?.isEmoji == true)
        let keycap = LiveBeeperMessagesWatchEngine.reaction(fromID: "+120255501011️⃣")
        #expect(keycap?.participantHandle == "+12025550101")
        #expect(keycap?.reactionKey == "1️⃣" && keycap?.isEmoji == true)

        let lock = NSLock()
        nonisolated(unsafe) var warnings: [String] = []
        let watch = LiveBeeperMessagesWatchEngine()
        let events = await watch.map(
            .deleteMessageReactions(threadID: "iMessage;-;+12025550101", messageID: "m1", ids: ["+12025550101é"]),
            onWarning: { code, _ in lock.withLock { warnings.append(code) } }
        )
        #expect(events.isEmpty)
        #expect(lock.withLock { warnings } == ["unkeyed_reaction_removal"])
    }

    @Test("SentMessageExpectation requires conversation verification when threadID is nil")
    func sentExpectationRequiresThreadOrJoinVerification() {
        let chat = "iMessage;-;+14155550199"
        let expectation = SentMessageExpectation(conversation: chat, text: "Hello", file: nil, link: nil)
        let noThread = PlatformSDK.Message(id: "m1", timestamp: 1, senderID: "self", text: "Hello", isSender: true)
        #expect(expectation.mismatch(noThread)?.contains("conversation") == true)
        #expect(expectation.mismatch(noThread, verifiedConversations: [chat]) == nil)
        #expect(
            expectation.mismatch(noThread, verifiedConversations: ["SMS;-;+14155550199"])?.contains("conversation")
                == true
        )
    }

    @Test("SQLite outgoingFileCandidates detects competing file sends after pre-dispatch ROWID")
    func sqliteOutgoingFileCandidatesDetectsCompetingSend() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("clip-\(UUID().uuidString.prefix(8)).txt")
        try Data("hello".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, style INTEGER);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, is_from_me INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        CREATE TABLE attachment (
            ROWID INTEGER PRIMARY KEY, transfer_name TEXT, filename TEXT, total_bytes INTEGER, mime_type TEXT
        );
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        INSERT INTO chat VALUES (1, 'iMessage;-;+14155550199', 45);
        INSERT INTO message VALUES (10, 'old', 1), (11, 'sent-a', 1), (12, 'sent-b', 1);
        INSERT INTO chat_message_join VALUES (1, 10, 100), (1, 11, 200), (1, 12, 201);
        INSERT INTO attachment VALUES (1, '\(fileURL.lastPathComponent)', NULL, 5, 'text/plain'),
                                      (2, '\(fileURL.lastPathComponent)', NULL, 5, 'text/plain');
        INSERT INTO message_attachment_join VALUES (11, 1), (12, 2);
        """)
        defer { try? FileManager.default.removeItem(at: database.url) }

        #expect(try database.store.latestOutgoingRowId(conversationId: "iMessage;-;+14155550199") == 12)
        let candidates = try database.store.outgoingFileCandidates(
            conversationId: "iMessage;-;+14155550199", afterRowId: 10
        )
        let expectation = SentMessageExpectation(
            conversation: "iMessage;-;+14155550199", text: nil, file: fileURL.path, link: nil
        )
        let matched = Set(candidates.filter {
            expectation.matchesFileMetadata(fileName: $0.fileName, fileSize: $0.totalBytes, mimeType: $0.mimeType)
        }.map(\.guid))
        #expect(matched == ["sent-a", "sent-b"])
    }

    @Test("createConversation does not reuse a 1-member group as an existing 1:1 DM")
    func createConversationDoesNotReuseSingleMemberGroup() async throws {
        let groupID = "iMessage;+;chat-former-group"
        let dmID = "iMessage;-;peer@example.invalid"
        let writeEngine = FixtureMessagesWriteEngine(
            createThreadOutcome: .conversation(conversationId: dmID, sentMessageId: "sent-dm"),
            matchingSnapshotsQueue: [
                [ParticipantConversationSnapshot(conversationId: groupID, isDirect: false)],
                [
                    ParticipantConversationSnapshot(conversationId: groupID, isDirect: false),
                    ParticipantConversationSnapshot(conversationId: dmID, latestMessageId: "sent-dm", isDirect: true)
                ]
            ]
        )
        let service = MessagesWriteService(
            writeEngine: writeEngine,
            readEngine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )
        let page = try await service.createConversation(
            .init(recipients: ["peer@example.invalid"], text: "Hello DM")
        )
        #expect(page.results.first?.status == "verified")
        #expect(page.results.first?.conversationId == dmID)
        #expect(page.results.first?.created == true)
        #expect(writeEngine.sendCalls.isEmpty)
    }

    @Test("loadAttachment accepts nil-srcURL offloaded files and isolates sibling SDK errors")
    func loadAttachmentOffloadedNilSrcAndSiblingErrorIsolation() async throws {
        let target = "iMessage;-;peer@example.invalid"
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-cloud-\(UUID().uuidString.prefix(8)).heic")
        try Data("heic-bytes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let offloaded = EngineAttachmentSnapshot(
            id: "cloud-1", type: "img", srcURL: nil, fileName: "IMG_001.heic", isLoading: true
        )
        let ready = EngineAttachmentSnapshot(
            id: "cloud-1", type: "img", srcURL: file.absoluteString, fileName: "IMG_001.heic", isLoading: false
        )
        let msg = EngineMessageSnapshot(
            id: "m-cloud", rowId: 1, threadId: target, timestamp: Date(),
            senderHandle: "peer@example.invalid", isFromMe: false, attachments: [offloaded]
        )
        let engine = SiblingErrorLoadAttachmentEngine(initial: msg, afterLoad: [ready])
        let service = MessagesWriteService(
            writeEngine: engine,
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: target)]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )
        let page = try await service.loadAttachment(.init(target: target, messageId: "m-cloud"))
        let receipt = try #require(page.results.first)
        #expect(receipt.status == "verified")
        #expect(receipt.downloaded == true)
        #expect(receipt.attachments?.first?.path == file.path)
    }
}

private final class EditSeedRecoveryEngine: MessagesReadEngine, @unchecked Sendable {
    let seeded: [EngineConversationSnapshot]
    let paged: [EngineConversationSnapshot]
    let changes: [String: [String: Date]]
    let messages: [String: [EngineMessageSnapshot]]

    init(
        seeded: [EngineConversationSnapshot],
        paged: [EngineConversationSnapshot],
        changes: [String: [String: Date]],
        messages: [String: [EngineMessageSnapshot]]
    ) {
        self.seeded = seeded
        self.paged = paged
        self.changes = changes
        self.messages = messages
    }

    func listConversations() async throws -> [EngineConversationSnapshot] { paged }

    func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        seeded.filter { ids.contains($0.id) }
    }

    func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult {
        position == nil
            ? ConversationListingResult(conversations: paged, warnings: [])
            : ConversationListingResult(conversations: [], warnings: [])
    }

    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot] {
        messages[conversationId] ?? []
    }

    func historyChanges(since: Date, before: Date?) async throws -> [String: [String: Date]] { changes }
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult { .init(hits: [], warnings: []) }
}

private final class SiblingErrorLoadAttachmentEngine: MessagesWriteEngine, @unchecked Sendable {
    private let initial: EngineMessageSnapshot
    private let afterLoad: [EngineAttachmentSnapshot]
    private var loaded = false

    init(initial: EngineMessageSnapshot, afterLoad: [EngineAttachmentSnapshot]) {
        self.initial = initial
        self.afterLoad = afterLoad
    }

    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome { .verified(messageId: "unused") }
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func readObservation(conversationId: String) async throws -> ConversationReadObservation { .read }
    func newestIncomingMessages(conversationId: String, afterMessageId: String)
        async throws -> [SmithErrorMessagePreview] { [] }
    func matchingConversations(normalizedHandles: Set<String>)
        async throws -> [ParticipantConversationSnapshot] { [] }
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool { true }

    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        guard messageId == initial.id else { return nil }
        return EngineMessageSnapshot(
            id: initial.id, rowId: initial.rowId, threadId: initial.threadId, timestamp: initial.timestamp,
            senderHandle: initial.senderHandle, isFromMe: initial.isFromMe,
            attachments: loaded ? afterLoad : initial.attachments
        )
    }

    func conversationIds(containingMessage messageId: String) async throws -> Set<String> {
        messageId == initial.id ? [initial.threadId] : []
    }

    func setReaction(conversationId: String, messageId: String, reactionKey: String, active: Bool)
        async throws -> EngineReactionOutcome { .applied }
    func editMessage(conversationId: String, messageId: String, text: String) async throws {}
    func undoSend(conversationId: String, messageId: String) async throws {}
    func markAsUnread(conversationId: String) async throws {}
    func setMuted(conversationId: String, muted: Bool) async throws {}
    func notifyAnyway(conversationId: String) async throws {}

    func loadAttachment(conversationId: String, messageId: String) async throws {
        loaded = true
        throw SmithError(
            code: "write_unconfirmed",
            message: "Sibling attachment part failed transfer.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
