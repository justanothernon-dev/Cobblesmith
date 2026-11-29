import Foundation
import GrannyCore
@testable import GrannyMessages
import SQLite3
import Testing

@Suite("Advanced Messages writes")
struct MessagesAdvancedWritesUnitTests {
    private let target = "iMessage;-;fixture@example.invalid"
    private let other = "iMessage;-;other@example.invalid"

    private func fixture(
        base: FixtureMessagesWriteEngine = .init(), unread: [Bool] = [],
        failures: [String: GrannyError] = [:], locked: Bool = false, preview: Bool = false
    ) -> (MessagesAdvancedWriteService, FixtureMessagesAdvancedWriteEngine) {
        let engine = FixtureMessagesAdvancedWriteEngine(
            base: base, messages: [.init(id: "child", rowId: 1, threadId: target, timestamp: Date(),
                                        senderHandle: "fixture@example.invalid", isFromMe: false,
                                        linkedMessageId: "root")],
            replyOutcome: .init(confirmed: true, messageId: "sent", linkedMessageId: "root"),
            unreadQueues: [target: unread], failingTargets: failures
        )
        let chats = [target, other].map { identifier in
            EngineConversationSnapshot(id: identifier, participants: [
                .init(handle: String(identifier.split(separator: ";").last ?? ""))
            ])
        }
        let service = MessagesAdvancedWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: chats),
            contactResolver: .init(store: FixtureContactStore()),
            runtime: FixtureWriteHostRuntime(screenLocked: locked),
            config: .init(messages: .init(defaultDryRun: preview))
        )
        return (service, engine)
    }

    @Test func fileReply() async throws {
        let (service, engine) = fixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("attachment".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await service.reply(.init(target: target, messageId: "child", filePath: file.path))
        #expect(result.exitCode == .success)
        #expect(result.results.first?.sentMessageId == "sent")
        #expect(engine.actionLog == ["sendReply:\(target):root"])
    }

    @Test func replyPreviewResolvesHandleAndRoot() async throws {
        let (service, engine) = fixture(locked: true, preview: true)
        let result = try await service.reply(.init(target: "FIXTURE@example.invalid", messageId: "child", text: "test"))
        #expect(result.meta.dryRun == true)
        #expect(result.results.first?.threadRootId == "root")
        #expect(result.results.first?.status == "dry_run")
        #expect(engine.actionLog.isEmpty)
    }

    @Test func replyFreshnessGuard() async throws {
        let newer = GrannyErrorMessagePreview(id: "newer", timestamp: "now", sender: "fixture", text: "update")
        let (service, engine) = fixture(base: .init(unseenByConversation: [target: [newer]]))
        do {
            _ = try await service.reply(.init(target: target, messageId: "child", text: "test", expectLatest: "anchor"))
            Issue.record("Expected the freshness guard to block the reply")
        } catch let error as GrannyError {
            #expect(error.code == "new_messages_arrived" && error.exitCode == .permissionOrGuardBlocked)
            #expect(error.retrySafe && error.newMessages == [newer])
        }
        #expect(engine.actionLog.isEmpty)
    }

    @Test(arguments: ["HEART", "Like", "dislike", "laugh", "emphasize", "question", "👩🏽‍💻", "1️⃣"])
    func acceptedReaction(_ key: String) async throws {
        let (service, engine) = fixture()
        _ = try await service.react(.init(target: target, messageId: "child", reaction: key))
        #expect(engine.lastReactionKey == key.lowercased())
    }

    @Test(arguments: ["two words", "", "xy", "🙂🙂", "1", "#"])
    func invalidReaction(_ key: String) async throws {
        let (service, engine) = fixture()
        do {
            _ = try await service.unreact(.init(target: target, messageId: "child", reaction: key))
            Issue.record("Expected invalid reaction to be rejected")
        } catch let error as GrannyError {
            #expect(error.exitCode == .usageError)
        }
        #expect(engine.actionLog.isEmpty)
    }

    @Test(arguments: [false, true])
    func ladderStopsWhenRead(_ needsOpen: Bool) async throws {
        let (service, engine) = fixture(unread: needsOpen ? [true, false] : [false])
        let output = try await service.markRead(.init(targets: [target]))
        #expect(output.results.first?.markedRead == true)
        let first = ["sendReadReceipt:\(target)"]
        #expect(engine.actionLog == (needsOpen ? first + ["openConversation:\(target)"] : first))
    }

    @Test(arguments: [false, true])
    func batchContinuesAfterFailure(_ unmute: Bool) async throws {
        let (service, _) = fixture(failures: [target: .init(code: "fixture_failure", message: "failed")])
        let options = MessagesBatchTargetOptions(targets: [target, other])
        let output = try await (unmute ? service.unmute(options) : service.markUnread(options))
        #expect(output.exitCode == .runtimeOrUncertainFailure)
        #expect(output.results.map(\.conversationId) == [target, other])
        #expect(output.results.first?.error?.code == "fixture_failure")
        #expect(output.results.last?.status == "verified")
    }

    @Test func notifyPreview() async throws {
        let (service, engine) = fixture(locked: true)
        let output = try await service.notifyAnyway(.init(target: target, dryRun: true))
        #expect(output.exitCode == .success && output.results.first?.status == "dry_run")
        #expect(engine.actionLog.isEmpty)
    }

    @Test func replyRequiresPositiveEvidence() async throws {
        let (service, engine) = fixture()
        for link in [nil, "root"] as [String?] {
            engine.setReplyOutcome(.init(confirmed: false, messageId: "sent", linkedMessageId: link))
            let output = try await service.reply(.init(target: target, messageId: "child", text: "test"))
            #expect(output.exitCode == .runtimeOrUncertainFailure && output.results.first?.retrySafe == false)
            #expect(output.results.first?.warning == (link == nil ? "reply_thread_mismatch" : "reply_unconfirmed"))
        }
        #expect(engine.actionLog == Array(repeating: "sendReply:\(target):root", count: 2))
    }

    @Test func lockedReplyStopsBeforeDispatch() async throws {
        let (service, engine) = fixture(locked: true)
        do {
            _ = try await service.reply(.init(target: target, messageId: "child", text: "test"))
            Issue.record("Expected a screen lock error")
        } catch let error as GrannyError {
            #expect(error.code == "screen_locked" && error.exitCode == .permissionOrGuardBlocked && error.retrySafe)
        }
        #expect(engine.actionLog.isEmpty)
    }

    @Test func verifiedReplyWithFailedCleanup() async throws {
        let base = FixtureMessagesWriteEngine(unreadByConversation: [target: true],
                                              readReceiptError: GrannyError(code: "cleanup_failed", message: "failed"))
        let (service, engine) = fixture(base: base)
        let result = try await service.reply(.init(target: target, messageId: "child", text: "test"))
        let item = try #require(result.results.first)
        #expect(result.exitCode == .success && item.status == "verified")
        #expect(item.markedRead == false && item.warning != nil)
        #expect(engine.actionLog == ["sendReply:\(target):root", "sendReadReceipt:\(target)"])
    }

    @Test func originatorFallbackIsScopedAndPreservesMultipartRoot() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var database: OpaquePointer?
        try #require(sqlite3_open(file.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let schema = """
        CREATE TABLE chat (guid TEXT);
        CREATE TABLE message (guid TEXT, thread_originator_guid TEXT, thread_originator_part TEXT);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat VALUES ('first'), ('second');
        INSERT INTO message VALUES ('child', 'root', '2:0'), ('root', NULL, NULL);
        INSERT INTO chat_message_join VALUES (1, 1), (1, 2);
        """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
        let store = SQLiteChatStore(databaseURL: file)
        #expect(try store.replyOriginator(conversationId: "first", messageGuid: "child") == "root_2")
        #expect(try store.replyOriginator(conversationId: "first", messageGuid: "root") == nil)
        do {
            _ = try store.replyOriginator(conversationId: "second", messageGuid: "child")
            Issue.record("Expected cross-Conversation lookup to fail")
        } catch let error as GrannyError {
            #expect(error.exitCode == .notFound)
        }
    }

    @Test func unsupportedCLI() throws {
        let stubs = ["rename-group", "add-member", "remove-member", "leave-group", "group-photo",
                     "schedule", "delete-for-me"]
        let arguments = stubs.map { [$0, "sample", "--unused"] } + [
            ["reply", "sample", "--message", "child", "--text", "hello", "--schedule", "later"],
            ["new", "--to", "user@example.invalid", "--text", "hello", "--account", "other"],
            ["send", "sample", "--text", "hello", "--rich-format"],
            ["edit", "sample", "--message", "child", "--text", "hello", "--effect", "slam"],
            ["undo-send", "sample", "--message", "child", "--for-me"],
            ["react", "sample", "--message", "child", "--reaction", "heart", "--sticker"],
            ["unreact", "sample", "--message", "child", "--sticker"]
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for args in arguments {
            let process = Process()
            process.executableURL = root.appendingPathComponent(".build/debug/granny")
            process.arguments = ["messages"] + args + ["--direct"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 2, "\(args)")
            let error = try JSONDecoder().decode(GrannyErrorEnvelope.self, from: data).error
            #expect(error.code == "unsupported_sip_on" && !error.retrySafe, "\(args)")
        }
    }
}
