import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

@Suite("Advanced Messages writes")
struct MessagesAdvancedWritesUnitTests {
    private let target = "iMessage;-;fixture@example.invalid"
    private let other = "iMessage;-;other@example.invalid"
    private let third = "iMessage;-;third@example.invalid"

    private func fixture(
        engine: FixtureMessagesWriteEngine? = nil, messages: [EngineMessageSnapshot]? = nil,
        locked: Bool = false
    ) -> (MessagesWriteService, FixtureMessagesWriteEngine) {
        let child = EngineMessageSnapshot(id: "child", rowId: 1, threadId: target, timestamp: Date(),
                                          senderHandle: "fixture@example.invalid", isFromMe: false,
                                          linkedMessageId: "root")
        let engine = engine ?? FixtureMessagesWriteEngine(messages: messages ?? [child])
        let chats = [target, other, third].map { identifier in
            EngineConversationSnapshot(id: identifier, participants: [
                .init(handle: String(identifier.split(separator: ";").last ?? ""))
            ])
        }
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: chats),
            contactResolver: .init(store: FixtureContactStore()), isScreenLocked: { locked }
        )
        return (service, engine)
    }

    private func snapshot(_ id: String, mine: Bool = true, errored: Bool = false,
                          status: EngineSendStatus = .settled) -> EngineMessageSnapshot {
        .init(id: id, rowId: 1, threadId: target, timestamp: Date(), senderHandle: "", isFromMe: mine,
              isErrored: errored, sendStatus: status)
    }

    @Test func fileReplyTargetsResolvedRoot() async throws {
        let (service, engine) = fixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("attachment".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await service.send(.init(target: target, filePath: file.path, replyTo: "child"))
        #expect(result.resolvedExitCode == .success)
        #expect(result.results.first?.sentMessageId == "sent-1" && result.results.first?.threadRootId == "root")
        #expect(engine.actionLog == ["sendReply:\(target):root"])
    }

    @Test("--expect-latest blocks before dispatch and shows at most the newest 20 new Messages")
    func replyFreshnessGuardCapsPreview() async throws {
        let unseen = (1...23).map {
            SmithErrorMessagePreview(id: "new-\($0)", timestamp: "now", sender: "fixture", text: "update \($0)")
        }
        let child = EngineMessageSnapshot(id: "child", rowId: 1, threadId: target, timestamp: Date(),
                                          senderHandle: "fixture@example.invalid", isFromMe: false)
        let (service, engine) = fixture(engine: .init(unseenByConversation: [target: unseen], messages: [child]))
        let error = await #expect(throws: SmithError.self) {
            _ = try await service.send(.init(target: target, texts: ["test"], replyTo: "child", expectLatest: "a"))
        }
        #expect(error?.code == "new_messages_arrived" && error?.exitCode == .permissionOrGuardBlocked)
        #expect(error?.retrySafe == true && error?.newMessages?.map(\.id) == unseen.suffix(20).map(\.id))
        #expect(error?.hint?.contains("3 earlier") == true)
        #expect(engine.sendCalls.isEmpty)
    }

    @Test(arguments: ["HEART", "Like", "dislike", "laugh", "emphasize", "question", "😂", "❤️", "1️⃣"])
    func acceptedReaction(_ key: String) async throws {
        let (service, engine) = fixture()
        _ = try await service.react(.init(target: target, messageId: "child", reaction: key))
        let expected = ReactionStorageKey.classicKeys.contains(key.lowercased()) ? key.lowercased() : key
        #expect(engine.lastReactionKey == expected)
    }

    @Test(arguments: ["two words", "", "xy", "🙂🙂", "1", "#", "love", "haha", "👩🏽‍💻", "👍🏿"])
    func invalidReaction(_ key: String) async throws {
        let (service, engine) = fixture()
        let error = await #expect(throws: SmithError.self) {
            _ = try await service.react(.init(target: target, messageId: "child", reaction: key, remove: true))
        }
        #expect(error?.exitCode == .usageError)
        if key.unicodeScalars.contains(where: { (0x1F3FB...0x1F3FF).contains($0.value) }) {
            #expect(error?.code == "unsupported_reaction_modifier")
            #expect(error?.hint?.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } == false)
        }
        #expect(engine.actionLog.isEmpty)
    }

    @Test("S-11: unsend refuses failed and pending targets before dispatch and verifies settled ones")
    func undoSendFailsClosed() async throws {
        let messages = [snapshot("failed", errored: true), snapshot("rejected", status: .failed),
                        snapshot("pending", status: .pending), snapshot("unknown", status: .indeterminate),
                        snapshot("settled")]
        let (service, engine) = fixture(messages: messages)
        for (id, code) in [("failed", "cannot_unsend_failed_message"), ("rejected", "cannot_unsend_failed_message"),
                           ("pending", "cannot_unsend_pending_message"), ("unknown", "cannot_unsend_pending_message")] {
            let error = await #expect(throws: SmithError.self) {
                _ = try await service.unsend(.init(target: target, messageId: id))
            }
            #expect(error?.code == code && error?.exitCode == .permissionOrGuardBlocked && error?.retrySafe == true)
        }
        #expect(engine.actionLog.isEmpty)
        let undone = try await service.unsend(.init(target: target, messageId: "settled"))
        #expect(undone.results.first?.status == "verified" && engine.actionLog == ["unsend:\(target):settled"])
    }

    @Test("A post-dispatch unsend readback failure is an Uncertain Write")
    func undoSendMissingReadbackIsUncertain() async throws {
        let engine = FixtureMessagesWriteEngine(
            messages: [snapshot("settled")],
            failingTargets: [target: SmithError(code: "unsend_unconfirmed", message: "No readback",
                                                exitCode: .runtimeOrUncertainFailure)]
        )
        let (service, _) = fixture(engine: engine)
        let output = try await service.unsend(.init(target: target, messageId: "settled"))
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(output.results.first?.status == "uncertain" && output.results.first?.retrySafe == false)
        #expect(output.results.first?.error?.code == "unsend_unconfirmed")
    }

    @Test("S-13: a post-dispatch failure (even on item 1) is uncertain, stops dispatch, and leaves the rest not_sent")
    func sequentialBatchStopsAfterDispatchFailure() async throws {
        let failure = SmithError(code: "fixture_failure", message: "failed")
        for (failing, expected) in [(target, ["uncertain", "not_sent", "not_sent"]),
                                    (other, ["verified", "uncertain", "not_sent"])] {
            let (service, engine) = fixture(engine: .init(failingTargets: [failing: failure]))
            let output = try await service.update(.init(targets: [target, other, third], field: .muted(true)))
            #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
            #expect(output.results.map(\.status) == expected)
            #expect(output.results.map(\.conversationId) == [target, other, third])
            #expect(output.results.first { $0.status == "uncertain" }?.retrySafe == false)
            #expect(output.results.filter { $0.status == "not_sent" }.allSatisfy { $0.retrySafe == true })
            #expect(!engine.actionLog.contains("mute:\(third)"))
        }
    }

    @Test("S-13: a guard before any dispatch exits 4; a later guard keeps earlier receipts and stops")
    func sequentialBatchPreDispatchGuards() async throws {
        let (locked, lockedEngine) = fixture(locked: true)
        let lockError = await #expect(throws: SmithError.self) {
            _ = try await locked.update(.init(targets: [target, other], field: .muted(true)))
        }
        #expect(lockError?.code == "screen_locked" && lockError?.retrySafe == true && lockedEngine.actionLog.isEmpty)

        let engine = FixtureMessagesWriteEngine(readStates: [target: .read, other: .noIncomingRows, third: .read])
        let (service, _) = fixture(engine: engine)
        let output = try await service.update(.init(targets: [target, other, third], field: .read(false)))
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(output.results.map(\.status) == ["verified", "not_sent", "not_sent"])
        #expect(output.results[1].warning == "cannot_verify_unread_state" && output.results[1].retrySafe == true)
        #expect(engine.actionLog == ["markAsUnread:\(target)"])
    }

    @Test("A target that never resolves fails alone while the batch continues")
    func unresolvedTargetFailsAlone() async throws {
        let (service, engine) = fixture()
        let output = try await service.update(.init(targets: ["iMessage;-;missing@example.invalid", target],
                                                    field: .muted(true)))
        #expect(output.results.map(\.status) == ["failed", "verified"])
        #expect(output.results.first?.error?.code == "target_not_found")
        #expect(output.results.last?.muted == true)
        #expect(engine.actionLog == ["mute:\(target)"])
    }

    // Proves an unmute cannot be proved (Beeper reads a missing Hide Alerts list as "not muted"), so it is uncertain.
    @Test("update --muted false dispatches once and reports an unproved unmute as uncertain")
    func unmuteIsUncertain() async throws {
        let (service, engine) = fixture()
        let output = try await service.update(.init(targets: [target], field: .muted(false)))
        let receipt = try #require(output.results.first)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false && receipt.muted == false)
        #expect(receipt.warning == "unmute_unproved" && output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(engine.actionLog == ["unmute:\(target)"])
    }

    // Proves read housekeeping is a verified no-op without dispatch when nothing needs sending.
    @Test("update --read true on an already-read or outgoing-only Conversation sends nothing")
    func markReadNoOps() async throws {
        let engine = FixtureMessagesWriteEngine(readStates: [target: .read, other: .noIncomingRows])
        let (service, _) = fixture(engine: engine)
        let output = try await service.update(.init(targets: [target, other], field: .read(true)))
        #expect(output.resolvedExitCode == .success && output.results.map(\.status) == ["verified", "verified"])
        #expect(output.results.allSatisfy { $0.read == true && $0.hint != nil && $0.markedRead == nil })
        #expect(engine.actionLog.isEmpty)
    }

    // Proves invalid update shapes stop in validation before any Conversation is touched.
    @Test("update rejects no IDs and duplicate IDs before dispatch")
    func updateValidation() async throws {
        let (service, engine) = fixture()
        for targets in [[], [target, target]] {
            let error = await #expect(throws: SmithError.self) {
                _ = try await service.update(.init(targets: targets, field: .read(true)))
            }
            #expect(error?.exitCode == .usageError)
        }
        #expect(engine.actionLog.isEmpty)
    }
}

extension MessagesAdvancedWritesUnitTests {
    @Test("S-14: load-attachment refuses multi-Conversation joins, foreign, empty and virtual-only parts pre-UI")
    func loadAttachmentPreDispatchRefusals() async throws {
        let plugin = EngineAttachmentSnapshot(id: "dt", type: "img", fileName: "touch.pluginpayloadattachment")
        let virtual = EngineAttachmentSnapshot(id: "hw", type: "img", srcURL: "asset://account/handwriting/1")
        let file = EngineAttachmentSnapshot(id: "file", type: "img", srcURL: "file:///tmp/cbl-missing.heic",
                                            isLoading: true)
        let base = { (id: String, attachments: [EngineAttachmentSnapshot]) in
            EngineMessageSnapshot(id: id, rowId: 1, threadId: self.target, timestamp: Date(),
                                  senderHandle: "x", isFromMe: false, attachments: attachments)
        }
        let engine = FixtureMessagesWriteEngine(
            messages: [base("shared", [file]), base("empty", []), base("virtual", [plugin, virtual])],
            memberships: ["shared": [target, other], "foreign": [other]]
        )
        let (service, _) = fixture(engine: engine)
        for (id, code, exit) in [
            ("shared", "ambiguous_message_membership", SmithExitCode.permissionOrGuardBlocked),
            ("foreign", "message_not_found", .notFound), ("empty", "no_attachments", .usageError),
            ("virtual", "no_downloadable_attachments", .usageError)
        ] {
            let error = await #expect(throws: SmithError.self) {
                _ = try await service.loadAttachment(.init(target: target, messageId: id))
            }
            #expect(error?.code == code && error?.exitCode == exit, "\(id)")
        }
        #expect(engine.actionLog.isEmpty)
    }

    @Test("S-14: downloads verify the exact expected set, ignore virtual siblings, and stay uncertain otherwise")
    func loadAttachmentSetIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-set-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let folder = directory.appendingPathComponent("folder.heic", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = directory.appendingPathComponent("photo.heic")
        try Data("img".utf8).write(to: photo)
        let sibling = EngineAttachmentSnapshot(id: "dt", type: "img", fileName: "a.pluginpayloadattachment",
                                               isLoading: true)
        let pending = EngineAttachmentSnapshot(id: "photo", type: "img", srcURL: photo.absoluteString + ".tmp",
                                               isLoading: true)
        let ready = EngineAttachmentSnapshot(id: "photo", type: "img", srcURL: photo.absoluteString)
        let message = EngineMessageSnapshot(id: "m", rowId: 1, threadId: target, timestamp: Date(),
                                            senderHandle: "x", isFromMe: false, attachments: [pending, sibling])
        for (after, verified) in [([ready, sibling], true),
                                  ([EngineAttachmentSnapshot(id: "swap", type: "img", srcURL: photo.absoluteString)],
                                   false),
                                  ([EngineAttachmentSnapshot(id: "photo", type: "img", srcURL: folder.absoluteString)],
                                   false)] {
            let engine = FixtureMessagesWriteEngine(messages: [message], attachmentsAfterLoad: ["m": after])
            let (service, _) = fixture(engine: engine)
            let output = try await service.loadAttachment(.init(target: target, messageId: "m"))
            let receipt = try #require(output.results.first)
            #expect(receipt.status == (verified ? "verified" : "uncertain"))
            #expect(receipt.downloaded == (verified ? true : nil))
            #expect(receipt.attachments?.map(\.id) == (verified ? ["photo"] : nil))
            #expect(engine.actionLog == ["loadAttachment:\(target):m"])
        }
    }

    @Test("S-11: reaction proof keys on (part, type, emoji), direction and the latest self row")
    func reactionStorageProof() throws {
        // Row 7 is a self heart in another Conversation that shares the base Message; it never counts here.
        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, associated_message_guid TEXT,
                              associated_message_type INTEGER, associated_message_emoji TEXT, is_from_me INTEGER);
        INSERT INTO message VALUES (1, 'p:0/G', 2000, NULL, 1), (2, 'p:0/G', 3000, NULL, 1),
            (3, 'p:0/G', 2000, NULL, 0), (4, 'bp:G', 2006, '😂', 1), (5, 'p:1/G', 2001, NULL, 1),
            (6, 'p:0/G', 2001, NULL, 1), (7, 'p:0/G', 2000, NULL, 1);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        INSERT INTO chat VALUES (1, 'here'), (2, 'elsewhere');
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (1, 4), (1, 5), (1, 6), (2, 7);
        """)
        defer { database.remove() }
        let store = database.store
        func state(_ part: String, _ key: String, newerThan rowId: Int64 = .max) throws -> SelfReactionState {
            try store.selfReactionState(conversationId: "here", partId: part, key: ReactionStorageKey(key),
                                        newerThan: rowId)
        }
        let heart = try state("G", "heart")
        #expect(heart.maxRowId == 6 && heart.latestIsActive == false)
        #expect(try state("G", "😂").latestIsActive == true)
        #expect(try state("G", "laugh").latestIsActive == nil)
        #expect(try state("G_1", "like").maxRowId == 5)
        // add -> remove -> unrelated add: a later self "like" never proves a "heart" react.
        let afterHeart = try state("G", "heart", newerThan: 2)
        #expect(afterHeart.newerSelfTypes.isEmpty && afterHeart.latestIsActive != true)
        let removed = try state("G", "heart", newerThan: 1)
        #expect(removed.newerSelfTypes == [3000] && removed.latestIsActive == false)
        let elsewhere = try store.selfReactionState(conversationId: "elsewhere", partId: "G",
                                                    key: ReactionStorageKey("heart"))
        #expect(elsewhere.latestIsActive == true && elsewhere.maxRowId == 7)
    }

    @Test func originatorFallbackIsScopedAndPreservesMultipartRoot() throws {
        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (guid TEXT);
        CREATE TABLE message (guid TEXT, thread_originator_guid TEXT, thread_originator_part TEXT);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat VALUES ('first'), ('second');
        INSERT INTO message VALUES ('child', 'root', '2:0'), ('root', NULL, NULL);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 2);
        """)
        defer { database.remove() }
        let store = database.store
        #expect(try store.replyOriginator(conversationId: "first", messageGuid: "child") == "root_2")
        #expect(try store.replyOriginator(conversationId: "first", messageGuid: "root") == nil)
        #expect(try store.conversationGuids(containingMessageGuid: "child") == ["first"])
        #expect(try store.conversationGuids(containingMessageGuid: "root") == ["first", "second"])
        let error = #expect(throws: SmithError.self) {
            _ = try store.replyOriginator(conversationId: "second", messageGuid: "child")
        }
        #expect(error?.exitCode == .notFound)
    }

    // Proves the retired SIP-on grammar is gone: unknown verbs and flags are ordinary usage errors (exit 2).
    @Test func retiredSIPOnGrammarIsAnOrdinaryUsageError() async throws {
        let stubs = ["rename-group", "add-member", "remove-member", "leave-group", "group-photo",
                     "schedule", "delete-for-me", "notify-anyway"]
        let arguments = stubs.map { [$0, "sample"] } + [
            ["send", "sample", "--text", "hello", "--schedule", "later"],
            ["new", "--to", "user@example.invalid", "--text", "hello", "--account", "other"],
            ["new", "--to", "user@example.invalid", "--text", "hello", "--title", "Group"],
            ["send", "sample", "--text", "hello", "--rich-format"],
            ["edit", "sample", "--message", "child", "--text", "hello", "--effect", "slam"],
            ["unsend", "sample", "--message", "child", "--for-me"],
            ["react", "sample", "--message", "child", "--reaction", "heart", "--sticker"]
        ]
        for args in arguments {
            let result = try await TestProcess.run(executable: try TestCLI.executable(),
                                                   arguments: ["messages"] + args + ["--direct"])
            #expect(result.exitCode == 2, "\(args)")
            #expect(!result.stdout.contains("unsupported_sip_on"), "\(args)")
        }
    }
}

/// Batch sequencing on the Write Lane.
extension MessagesAdvancedWritesUnitTests {
    private var slow: String { "iMessage;-;+14155550951" }
    private var next: String { "iMessage;-;+14155550952" }

    private func batchHarness() -> (FixtureMessagesReadEngine, FixtureMessagesWriteEngine) {
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: slow, rowId: 1, participants: [.init(handle: "+14155550951")]),
            EngineConversationSnapshot(id: next, rowId: 2, participants: [.init(handle: "+14155550952")])
        ])
        let engine = FixtureMessagesWriteEngine(readStates: [slow: .unread, next: .unread],
                                                lateTargets: [slow: .milliseconds(300)])
        return (readEngine, engine)
    }

    @Test("S-13: cancelling during a non-cooperative item waits for it and never dispatches the next")
    func cancelledBatchStartsNoSecondDispatch() async throws {
        let (readEngine, engine) = batchHarness()
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)), isScreenLocked: { false }
        )
        let task = Task { try await service.update(MessagesUpdateOptions(targets: [slow, next], field: .read(true))) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let output = try await task.value
        #expect(output.results.map(\.status) == ["verified", "not_sent"])
        #expect(output.results[1].retrySafe == true && output.resolvedExitCode == .runtimeOrUncertainFailure)
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.actionLog == ["sendReadReceipt:\(slow)"])
    }

    @Test("S-13: the Write Lane stays held until a batch's late item returns")
    func laneHeldUntilLateItemReturns() async throws {
        let (readEngine, engine) = batchHarness()
        let processes = try SimulatedMessagesProcesses()
        let coordinator = MessagesHostCoordinator(
            readEngine: readEngine, writeEngine: engine,
            watchBroadcaster: MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine()),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            probe: processes.makeProbe()
        )
        let targets = (slow, next)
        async let batch = coordinator.performWrite { service -> Date in
            _ = try await service.update(.init(targets: [targets.0], field: .read(true)))
            return Date()
        }
        try await Task.sleep(for: .milliseconds(50))
        async let second = coordinator.performWrite { service -> Date in
            let started = Date()
            _ = try await service.update(.init(targets: [targets.1], field: .muted(true)))
            return started
        }
        let (finished, started) = try await (batch, second)
        #expect(started >= finished)
        #expect(engine.actionLog == ["sendReadReceipt:\(slow)", "mute:\(next)"])
        try await coordinator.shutdown()
    }
}
