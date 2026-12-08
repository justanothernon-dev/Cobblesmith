import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import SQLite3
import Testing

/// A group Conversation's real title is a target on reads and writes; any clash stops with exit 10.
@Suite("Messages group-title targets")
struct MessagesTitleTargetTests {
    private static let bookClub = EngineConversationSnapshot(
        id: "iMessage;+;chat-book", type: "group", title: "Book Club",
        participants: [.init(handle: "+15550100121"), .init(handle: "+15550100122"),
                       .init(handle: "+15550100199", isSelf: true)]
    )
    private static let averyGroup = EngineConversationSnapshot(
        id: "iMessage;+;chat-avery", type: "group", title: "Avery Stone",
        participants: [.init(handle: "+15550100131"), .init(handle: "+15550100199", isSelf: true)]
    )
    private static let averyOneToOne = EngineConversationSnapshot(
        id: "iMessage;-;+15550100141", type: "single",
        participants: [.init(handle: "+15550100141"), .init(handle: "+15550100199", isSelf: true)]
    )
    private static let averyCard = ContactCard(id: "card-avery", displayName: "Avery Stone",
                                               phoneHandles: ["+15550100141"])

    /// Both resolvers share one rule, so every case runs through each.
    enum Path: CaseIterable, Sendable { case read, write }

    private static func resolve(
        _ query: String, on path: Path, conversations: [EngineConversationSnapshot] = [],
        engine supplied: (any MessagesReadEngine)? = nil,
        cards: [ContactCard] = [], status: ContactsAccessStatus = .granted
    ) async throws -> String {
        let engine = supplied ?? FixtureMessagesReadEngine(conversations: conversations)
        let contacts = ContactResolver(store: FixtureContactStore(status: status, cards: cards))
        switch path {
        case .read:
            let service = MessagesReadService(engine: engine, contactResolver: contacts)
            return try await service.resolveTarget(query).conversation.id
        case .write:
            return try await MessagesWriteShared.resolveConversationTarget(
                query, readEngine: engine, contactResolver: contacts
            )
        }
    }

    @Test("An exact group title resolves, ignoring case and surrounding whitespace", arguments: Path.allCases)
    func exactTitleResolves(path: Path) async throws {
        let resolved = try await Self.resolve("  book CLUB ", on: path, conversations: [Self.bookClub])
        #expect(resolved == Self.bookClub.id)
    }

    @Test("A partial title or a one-to-one display name is not a title target", arguments: Path.allCases)
    func partialAndOneToOneDoNotMatch(path: Path) async throws {
        let named = EngineConversationSnapshot(id: "iMessage;-;+15550100151", type: "single", title: "Book Club",
                                               participants: [.init(handle: "+15550100151")])
        for query in ["Book", "Book Club"] {
            let conversations = query == "Book" ? [Self.bookClub] : [named]
            let error = await #expect(throws: SmithError.self) {
                _ = try await Self.resolve(query, on: path, conversations: conversations)
            }
            #expect(error?.exitCode == .notFound)
        }
    }

    @Test("Two groups with the same title exit 10 with both", arguments: Path.allCases)
    func duplicateTitlesAreAmbiguous(path: Path) async throws {
        let twin = EngineConversationSnapshot(id: "iMessage;+;chat-book-2", type: "group", title: "book club",
                                              participants: [.init(handle: "+15550100161")])
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Book Club", on: path, conversations: [Self.bookClub, twin])
        }
        #expect(error?.exitCode == .ambiguousTarget)
        #expect(Set(error?.candidates?.map(\.id) ?? []) == [Self.bookClub.id, twin.id])
    }

    @Test("A title that is also a Contact Card name exits 10 even when the card has no Conversation",
          arguments: Path.allCases)
    func titleClashWithCardWithoutConversation(path: Path) async throws {
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Avery Stone", on: path, conversations: [Self.averyGroup],
                                       cards: [Self.averyCard])
        }
        #expect(error?.exitCode == .ambiguousTarget)
        // A card with no Conversation is offered by its Handle so the caller can still choose it.
        #expect(error?.candidates?.map(\.id) == [Self.averyGroup.id, "+15550100141"])
    }

    @Test("A title clash with a card's one-to-one offers that Conversation's id", arguments: Path.allCases)
    func titleClashWithCardOneToOne(path: Path) async throws {
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Avery Stone", on: path,
                                       conversations: [Self.averyGroup, Self.averyOneToOne], cards: [Self.averyCard])
        }
        #expect(error?.exitCode == .ambiguousTarget)
        #expect(error?.candidates?.map(\.id) == [Self.averyGroup.id, Self.averyOneToOne.id])
    }

    @Test("A Contact-ambiguous name plus a matching group title exits 10 with every candidate",
          arguments: Path.allCases)
    func contactAmbiguousPlusTitle(path: Path) async throws {
        let twin = ContactCard(id: "card-avery-2", displayName: "Avery Stone", phoneHandles: ["+15550100142"])
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Avery Stone", on: path, conversations: [Self.averyGroup],
                                       cards: [Self.averyCard, twin])
        }
        #expect(error?.exitCode == .ambiguousTarget)
        #expect(Set(error?.candidates?.map(\.id) ?? []) == [Self.averyGroup.id, "+15550100141", "+15550100142"])
    }

    @Test("A same-titled group that fails to load never narrows the choice to one", arguments: Path.allCases)
    func loadFailureNeverNarrows(path: Path) async throws {
        let broken = EngineConversationSnapshot(
            id: "iMessage;+;chat-book-2", loadError: .init(code: "messages_load_failed", message: "Invented failure")
        )
        let ids: Set<String> = [Self.bookClub.id, broken.id]
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Book Club", on: path, engine: TitleIndexEngine(
                base: FixtureMessagesReadEngine(conversations: [Self.bookClub, broken]), titleIDs: ids
            ))
        }
        #expect(error?.exitCode == .ambiguousTarget)
        #expect(Set(error?.candidates?.map(\.id) ?? []) == ids)
        let lone = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Book Club", on: path, engine: TitleIndexEngine(
                base: FixtureMessagesReadEngine(conversations: [broken]), titleIDs: [broken.id]
            ))
        }
        #expect(lone?.code == "messages_load_failed")
    }

    @Test("A group title containing a semicolon is still a target", arguments: Path.allCases)
    func semicolonTitle(path: Path) async throws {
        let mixed = EngineConversationSnapshot(id: "iMessage;+;chat-mixed", type: "group", title: "Mine; Yours",
                                               participants: [.init(handle: "+15550100191")])
        #expect(try await Self.resolve("mine; yours", on: path, conversations: [mixed]) == mixed.id)
    }

    @Test("send to a clashing title or without Contacts access dispatches nothing")
    func sendClashAndDeniedDispatchNothing() async throws {
        for (status, cards, exit) in [(ContactsAccessStatus.granted, [Self.averyCard], SmithExitCode.ambiguousTarget),
                                      (.denied, [], .permissionOrGuardBlocked)] {
            let engine = FixtureMessagesWriteEngine()
            let service = MessagesWriteService(
                writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [Self.averyGroup]),
                contactResolver: ContactResolver(store: FixtureContactStore(status: status, cards: cards)),
                runtime: FixtureSecondaryMessagesRuntime()
            )
            let error = await #expect(throws: SmithError.self) {
                _ = try await service.send(.init(target: "Avery Stone", texts: ["Invented hello"], dryRun: false))
            }
            #expect(error?.exitCode == exit)
            #expect(engine.sendCalls.isEmpty)
        }
    }

    @Test("Without Contacts access a title target fails closed with exit 4", arguments: Path.allCases)
    func deniedContactsFailsClosed(path: Path) async throws {
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.resolve("Book Club", on: path, conversations: [Self.bookClub], status: .denied)
        }
        #expect(error?.exitCode == .permissionOrGuardBlocked)
        #expect(error?.code == "contacts_permission_required")
    }

    @Test("send --dry-run to a group title previews that group and dispatches nothing")
    func sendDryRunToTitle() async throws {
        let engine = FixtureMessagesWriteEngine()
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [Self.bookClub]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureSecondaryMessagesRuntime()
        )
        let output = try await service.send(.init(target: "Book Club", texts: ["Invented hello"], dryRun: true))
        #expect(output.results.map(\.status) == ["dry_run"])
        #expect(output.results.first?.conversationId == Self.bookClub.id)
        #expect(engine.sendCalls.isEmpty)
    }

    @Test("Title matching folds case beyond ASCII")
    func unicodeCaseFolding() {
        #expect(MessagesTargetMatching.titleEquals("Équipe", " ÉQUIPE"))
        #expect(MessagesTargetMatching.titleEquals("Équipe", "équipe"))
        #expect(!MessagesTargetMatching.titleEquals("Équipe", "Equipe"))
        #expect(!MessagesTargetMatching.titleEquals("  ", ""))
    }

    @Test("titledConversations returns only Conversations with a non-empty display name")
    func titledConversationsSQL() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tt-\(UUID().uuidString.prefix(8)).db")
        defer { try? FileManager.default.removeItem(at: url) }
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let created = sqlite3_exec(database, """
        CREATE TABLE chat (guid TEXT, display_name TEXT);
        INSERT INTO chat VALUES ('g-1', 'Book Club'), ('g-2', ' book club'), ('g-3', ''), ('g-4', NULL);
        """, nil, nil, nil)
        sqlite3_close(database)
        try #require(created == SQLITE_OK)
        let rows = try SQLiteChatStore(databaseURL: url).titledConversations()
        #expect(rows.map(\.guid).sorted() == ["g-1", "g-2"])
    }
}

/// Reports title matches the way `chat.db` does, before any Conversation loads.
private struct TitleIndexEngine: MessagesReadEngine {
    let base: FixtureMessagesReadEngine
    let titleIDs: Set<String>

    func conversationIDs(matchingTitle title: String) async throws -> Set<String> { titleIDs }
    func listConversations() async throws -> [EngineConversationSnapshot] { try await base.listConversations() }
    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        try await base.listMessages(conversationId: conversationId)
    }
    func resolveAttachmentPath(attachmentId: String, srcURL: String?) throws -> AttachmentPathResolution {
        try base.resolveAttachmentPath(attachmentId: attachmentId, srcURL: srcURL)
    }
}
