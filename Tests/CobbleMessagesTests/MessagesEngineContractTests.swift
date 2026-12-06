import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing
@testable import CobbleMessages

struct MessagesEngineContractTests {
    private let chat = "iMessage;-;fixture@example.invalid"
    private let resolver = ContactResolver(store: FixtureContactStore())

    @Test(arguments: ["requested", "different", "unavailable"])
    func creationRequiresMatchingContent(_ readback: String) async throws {
        let outcome = EngineCreateThreadOutcome.conversation(conversationId: chat, sentMessageId: "out")
        let engine = FixtureMessagesWriteEngine(createThreadOutcome: outcome) { id, message in
            if readback == "unavailable" { throw POSIXError(.EIO) }
            return id == chat && message == "out" ? readback : nil
        }
        let service = MessagesWriteService(writeEngine: engine, readEngine: FixtureMessagesReadEngine(),
                                           contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime())
        let output = try await service.createConversation(.init(recipients: ["fixture@example.invalid"],
                                                                text: "requested", dryRun: false))
        let receipt = try #require(output.results.first)
        if readback == "requested" {
            #expect(output.resolvedExitCode == .success)
            #expect(receipt.status == "verified")
            #expect(receipt.sentMessageId == "out")
        } else {
            #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
            #expect(receipt.status == "uncertain")
            #expect(receipt.retrySafe == false)
        }
    }
}

extension MessagesEngineContractTests {
    @Test func directConversationLookupAndFallback() async throws {
        for engine in [IndexedReadFixture(id: chat), FixtureMessagesReadEngine(conversations: [.init(id: chat)])]
            as [any MessagesReadEngine] {
            let service = MessagesWriteService(writeEngine: FixtureMessagesWriteEngine(), readEngine: engine,
                                               contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime())
            let output = try await service.send(.init(target: chat, texts: ["preview"], dryRun: true))
            #expect(output.results.first?.conversationId == chat)
        }
    }

    @Test(arguments: [false, true])
    func markUnreadSkipsAnAlreadyUnreadConversation(_ unread: Bool) async throws {
        let engine = FixtureMessagesAdvancedWriteEngine(unreadQueues: [chat: [unread]])
        let service = MessagesAdvancedWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chat)]),
            contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime()
        )
        let output = try await service.markUnread(.init(targets: [chat], dryRun: false))
        #expect(output.results.first?.status == "verified")
        #expect(engine.actionLog == (unread ? [] : ["markAsUnread:\(chat)"]))
    }

    @Test func markUnreadWithoutAnIdempotentAdapterDispatchesEvenWhenUnread() async throws {
        let engine = FixtureMessagesWriteEngine(unreadByConversation: [chat: true])
        let service = MessagesAdvancedWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chat)]),
            contactResolver: resolver, runtime: FixtureSecondaryMessagesRuntime()
        )
        let output = try await service.markUnread(.init(targets: [chat], dryRun: false))
        #expect(output.results.first?.status == "verified")
        #expect(engine.markUnreadCalls == [chat])
    }

    @Test func boundedHistoryAndSearchUseEngineResults() async throws {
        let engine = IndexedReadFixture(id: chat)
        let service = MessagesReadService(engine: engine, contactResolver: resolver)
        let recent = try await service.recent()
        #expect((recent.outcome.warnings ?? []).contains("listing-warning"))
        #expect(recent.results.first?.turns.first?.messages.first?.id == "bounded")
        let search = try await service.search(.init(query: "needle", limit: 3))
        #expect(search.results.first?.message.id == "bounded")
    }

    @Test func watchCheckpointStopsBeforeUnjoinedMessage() async throws {
        let store = FixtureMessagesWatchStore(maxRowId: 103, unjoinedRowId: 101)
        let service = MessagesWatchService(watchEngine: FixtureMessagesWatchEngine(store: store),
                                           readEngine: FixtureMessagesReadEngine(), contactResolver: resolver)
        let (stream, ready) = AsyncStream.makeStream(of: Void.self)
        _ = try await service.run(.init(afterRowId: 100), emit: { line in
            if line.contains("\"type\":\"ready\"") {
                #expect(line.contains("\"highWaterRowId\":100"))
                ready.finish()
            }
        }, waitUntilCancelled: { for await _ in stream {} })
    }
}

private struct IndexedReadFixture: MessagesReadEngine {
    let id: String
    var message: EngineMessageSnapshot {
        .init(id: "bounded", rowId: 1, threadId: id, timestamp: Date(),
              senderHandle: "fixture@example.invalid", isFromMe: false, text: "needle")
    }

    func listConversations() async throws -> [EngineConversationSnapshot] { throw POSIXError(.ENOTSUP) }
    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] { [] }
    func resolveAttachmentPath(attachmentId: String, srcURL: String?) throws -> AttachmentPathResolution { .init() }

    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        identifier == id ? .init(id: id) : nil
    }

    func listConversationsWithWarnings() async throws -> ConversationListingResult {
        .init(conversations: [.init(id: id)], warnings: ["listing-warning"])
    }

    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot] {
        conversationId == id && request.minTurnCount == 2 ? [message] : []
    }

    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult? {
        let matches = request.selection.query == "needle" && request.limit == 3
        return .init(hits: matches ? [.init(conversation: .init(id: id), message: message)] : [], warnings: [])
    }
}
