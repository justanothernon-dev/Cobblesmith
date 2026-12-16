import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

@Suite("Messages Advanced Writes Acceptance")
struct MessagesAdvancedWritesAcceptanceTests {
    // Proves send --reply-to resolves a nested Message to its Thread Root once, quotes that root on a file and a
    // text in order, and turns a returned link to another root into an Uncertain Write that stops the rest.
    @Test("send --reply-to quotes one Thread Root on every item and flags a mismatched link as uncertain")
    func replyThreadRootNormalizationMismatchAndFileThenText() async throws {
        let chatID = "iMessage;-;+14155550931"
        let fixture = AdvancedWriteFixtures.makeReplyFixture(chatID: chatID, sendOutcomes: [
            .verified(messageId: "sent-file", linkedMessageId: "msg-root"),
            .verified(messageId: "sent-text", linkedMessageId: "msg-root"),
            .verified(messageId: "sent-bad-link", linkedMessageId: "wrong-root"),
            .uncertain(messageId: "sent-reported", warning: "reply_thread_mismatch", detail: "Wrong thread")
        ])
        let service = fixture.service

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-reply-\(UUID().uuidString).txt")
        try Data("file".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let both = try await service.send(MessagesSendOptions(
            target: chatID, texts: ["Nested answer"], filePath: tempFile.path, replyTo: "msg-nested"
        ))
        #expect(both.resolvedExitCode == .success)
        #expect(fixture.engine.lastReplyRoot == "msg-root")
        #expect(both.results.map(\.itemKind) == ["file", "text"])
        #expect(both.results.map(\.sentMessageId) == ["sent-file", "sent-text"])
        #expect(both.results.allSatisfy {
            $0.status == "verified" && $0.targetMessageId == "msg-nested" && $0.threadRootId == "msg-root"
        })

        for expectedId in ["sent-bad-link", "sent-reported"] {
            let mismatch = try await service.send(MessagesSendOptions(
                target: chatID, texts: ["Mismatch", "Never sent"], replyTo: "msg-nested"
            ))
            #expect(mismatch.resolvedExitCode == .runtimeOrUncertainFailure)
            #expect(mismatch.results.map(\.status) == ["uncertain", "not_sent"])
            let receipt = try #require(mismatch.results.first)
            #expect(receipt.retrySafe == false && receipt.warning == "reply_thread_mismatch")
            #expect(receipt.sentMessageId == expectedId)
            #expect(receipt.targetMessageId == "msg-nested" && receipt.threadRootId == "msg-root")
            #expect(mismatch.results[1].retrySafe == true)
        }
    }

    @Test("react, react --remove, edit and unsend verify keys, skip satisfied state, refuse bad input")
    func reactRemoveEditUnsendAndGuards() async throws {
        let chatID = "iMessage;-;+14155550931"
        let fixture = AdvancedWriteFixtures.makeReplyFixture(chatID: chatID)
        let service = fixture.service

        let stdReact = try await service.react(.init(target: chatID, messageId: "msg-root", reaction: "heart"))
        #expect(stdReact.resolvedExitCode == .success && stdReact.results.first?.status == "verified")

        let customReact = try await service.react(.init(target: chatID, messageId: "msg-root", reaction: "🔥"))
        #expect(customReact.resolvedExitCode == .success && fixture.engine.lastReactionKey == "🔥")

        let again = try await service.react(.init(target: chatID, messageId: "msg-root", reaction: "🔥"))
        #expect(again.results.first?.status == "verified" && again.results.first?.hint != nil)
        #expect(fixture.engine.actionLog.filter { $0.hasPrefix("addReaction") }.count == 2)

        let unreactOut = try await service.react(
            .init(target: chatID, messageId: "msg-root", reaction: "🔥", remove: true)
        )
        #expect(unreactOut.resolvedExitCode == .success)

        let editOut = try await service.edit(.init(target: chatID, messageId: "msg-root", text: "Fixed typo"))
        #expect(editOut.resolvedExitCode == .success && editOut.results.first?.status == "verified")

        let undoOut = try await service.unsend(.init(target: chatID, messageId: "msg-mine"))
        #expect(undoOut.resolvedExitCode == .success && undoOut.results.first?.status == "verified")

        for (reaction, code) in [("sticker", "unsupported_reaction"), ("👍🏽", "unsupported_reaction_modifier"),
                                 ("love", "usage_error")] {
            let error = await #expect(throws: SmithError.self) {
                _ = try await service.react(.init(target: chatID, messageId: "msg-root", reaction: reaction))
            }
            #expect(error?.exitCode == .usageError && error?.code == code)
        }
        let foreign = await #expect(throws: SmithError.self) {
            _ = try await service.react(.init(target: chatID, messageId: "msg-elsewhere", reaction: "like"))
        }
        #expect(foreign?.code == "message_not_found" && foreign?.exitCode == .notFound)
    }

    @Test("S-13: update --read true sends one read receipt and --read false follows the 3-state observation")
    func markReadDirectAndThreeStateMarkUnreadAcceptance() async throws {
        let (chat1, chat2) = ("iMessage;-;+14155550931", "iMessage;-;+14155550932")
        let cleared = AdvancedWriteFixtures.makeBatchFixture(chat1: chat1, chat2: chat2,
                                                              readStates: [chat1: .unread])
        let markRead = try await cleared.service.update(.init(targets: [chat1], field: .read(true)))
        #expect(markRead.resolvedExitCode == .success && markRead.results.first?.read == true)
        #expect(cleared.engine.actionLog == ["sendReadReceipt:\(chat1)"])

        let stuck = AdvancedWriteFixtures.makeBatchFixture(chat1: chat1, chat2: chat2, unreadQueues: [chat1: [true]])
        let stillUnread = try await stuck.service.update(.init(targets: [chat1, chat2], field: .read(true)))
        #expect(stillUnread.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(stillUnread.results.map(\.status) == ["uncertain", "not_sent"])
        #expect(stillUnread.results[0].retrySafe == false && stillUnread.results[1].retrySafe == true)

        let states = AdvancedWriteFixtures.makeBatchFixture(
            chat1: chat1, chat2: chat2, readStates: [chat1: .unread, chat2: .read]
        )
        let unread = try await states.service.update(.init(targets: [chat1, chat2], field: .read(false)))
        #expect(unread.resolvedExitCode == .success && unread.results.map(\.status) == ["verified", "verified"])
        #expect(states.engine.actionLog == ["markAsUnread:\(chat2)"])

        let outgoingOnly = AdvancedWriteFixtures.makeBatchFixture(chat1: chat1, chat2: chat2,
                                                                   readStates: [chat1: .noIncomingRows])
        let refused = await #expect(throws: SmithError.self) {
            _ = try await outgoingOnly.service.update(.init(targets: [chat1], field: .read(false)))
        }
        #expect(refused?.code == "cannot_verify_unread_state" && refused?.exitCode == .permissionOrGuardBlocked)
        #expect(refused?.retrySafe == true && outgoingOnly.engine.actionLog.isEmpty)
    }

    @Test("S-14: load-attachment returns local files without UI and verifies downloads with the voiceNote projection")
    func loadAttachmentFastPathAndDownload() async throws {
        let chatID = "iMessage;-;+14155550931"
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-load-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("memo.caf")
        try Data("voice".utf8).write(to: audio)
        let local = EngineAttachmentSnapshot(id: "att-1", type: "audio", srcURL: audio.absoluteString,
                                             fileName: "memo.caf", fileSize: 5, isVoiceNote: true)
        let offloaded = EngineAttachmentSnapshot(id: "att-1", type: "audio", srcURL: audio.absoluteString + ".gone",
                                                 fileName: "memo.caf", isVoiceNote: true, isLoading: true)
        let message = { (attachment: EngineAttachmentSnapshot) in
            EngineMessageSnapshot(id: "msg-voice", rowId: 1, threadId: chatID, timestamp: Date(),
                                  senderHandle: "+14155550931", isFromMe: false, attachments: [attachment])
        }

        let localFixture = AdvancedWriteFixtures.makeLoadFixture(chatID: chatID, message: message(local), locked: true)
        let fast = try await localFixture.service.loadAttachment(.init(target: chatID, messageId: "msg-voice"))
        let fastReceipt = try #require(fast.results.first)
        #expect(fast.resolvedExitCode == .success && fastReceipt.downloaded == false)
        #expect(fastReceipt.attachments == [MessageAttachmentItem(id: "att-1", type: "audio", path: audio.path,
                                                                 fileName: "memo.caf", fileSize: 5, voiceNote: true)])
        #expect(localFixture.engine.actionLog.isEmpty)
        let json = try #require(String(bytes: try JSONEncoder().encode(fastReceipt), encoding: .utf8))
        #expect(json.contains("\"voiceNote\":true") && json.contains("\"downloaded\":false"))

        let remote = AdvancedWriteFixtures.makeLoadFixture(chatID: chatID, message: message(offloaded),
                                                            afterLoad: [local])
        let fetched = try await remote.service.loadAttachment(.init(target: chatID, messageId: "msg-voice"))
        #expect(fetched.resolvedExitCode == .success && fetched.results.first?.downloaded == true)
        #expect(fetched.results.first?.attachments?.first?.path == audio.path)
        #expect(remote.engine.actionLog == ["loadAttachment:\(chatID):msg-voice"])
    }

    // Proves the help lists exactly the 11 public verbs and that retired verbs, including notify-anyway, exit 2.
    @Test("cobble messages exposes exactly the 11 public verbs and retired verbs exit 2")
    func cliExposesElevenVerbs() async throws {
        let binaryURL = try TestCLI.executable()
        let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        let listed = Set(help.stdout.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("  "), let word = trimmed.split(separator: " ").first else { return nil }
            return String(word)
        })
        let verbs: Set = ["list", "get", "search", "watch", "send", "new", "react", "edit", "unsend", "update",
                          "load-attachment"]
        #expect(verbs.isSubset(of: listed))
        for retired in [
            "recent", "unread", "owe", "who", "thread", "reply", "unreact", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway", "rename-group", "schedule", "index-scan"
        ] {
            #expect(!listed.contains(retired), "\(retired) is still listed")
        }
        for retired in ["notify-anyway", "reply", "mark-read", "rename-group", "schedule"] {
            let run = try await TestProcess.run(executable: binaryURL, arguments: ["messages", retired, "chat-1"])
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "\(retired)")
        }
    }
}

private enum AdvancedWriteFixtures {
    struct Harness {
        let service: MessagesWriteService
        let engine: FixtureMessagesWriteEngine
    }

    static func service(_ engine: FixtureMessagesWriteEngine, chats: [String], locked: Bool = false) -> Harness {
        let readEngine = FixtureMessagesReadEngine(conversations: chats.enumerated().map { index, chat in
            EngineConversationSnapshot(id: chat, rowId: Int64(index + 1), participants: [
                EngineParticipantSnapshot(handle: String(chat.split(separator: ";").last ?? ""))
            ])
        })
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { locked }
        )
        return Harness(service: service, engine: engine)
    }

    static func makeReplyFixture(chatID: String, sendOutcomes: [EngineSendOutcome] = [.verified(messageId: "s")])
        -> Harness {
        let now = Date()
        let messages = [
            EngineMessageSnapshot(id: "msg-root", rowId: 10, threadId: chatID, timestamp: now.addingTimeInterval(-60),
                                  senderHandle: "+14155550931", isFromMe: false, text: "Root message"),
            EngineMessageSnapshot(id: "msg-nested", rowId: 11, threadId: chatID, timestamp: now,
                                  senderHandle: "+14155550931", isFromMe: false, text: "Nested reply",
                                  linkedMessageId: "msg-root"),
            EngineMessageSnapshot(id: "msg-mine", rowId: 12, threadId: chatID, timestamp: now,
                                  senderHandle: "", isFromMe: true, text: "Mine"),
            EngineMessageSnapshot(id: "msg-elsewhere", rowId: 13, threadId: "iMessage;-;+14155550999",
                                  timestamp: now, senderHandle: "+14155550999", isFromMe: false, text: "Other")
        ]
        return service(FixtureMessagesWriteEngine(sendOutcomes: sendOutcomes, messages: messages), chats: [chatID])
    }

    static func makeBatchFixture(
        chat1: String, chat2: String, readStates: [String: ConversationReadObservation] = [:],
        unreadQueues: [String: [Bool]] = [:]
    ) -> Harness {
        service(FixtureMessagesWriteEngine(readStates: readStates, unreadQueues: unreadQueues), chats: [chat1, chat2])
    }

    static func makeLoadFixture(
        chatID: String, message: EngineMessageSnapshot, afterLoad: [EngineAttachmentSnapshot]? = nil,
        locked: Bool = false
    ) -> Harness {
        let engine = FixtureMessagesWriteEngine(messages: [message],
                                                attachmentsAfterLoad: afterLoad.map { [message.id: $0] } ?? [:])
        return service(engine, chats: [chatID], locked: locked)
    }
}
