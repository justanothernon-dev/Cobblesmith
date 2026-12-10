import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct Messages: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "messages",
        abstract: "Read and update Apple Messages Conversations as JSON.",
        subcommands: [
            MessagesUnread.self,
            MessagesRecent.self,
            MessagesOwe.self,
            ThreadRead.self,
            Search.self,
            Who.self,
            Watch.self,
            Send.self,
            New.self,
            Reply.self, React.self, Unreact.self, Edit.self, UndoSend.self,
            MarkRead.self, MarkUnread.self, Mute.self, Unmute.self, NotifyAnyway.self, LoadAttachment.self,
            IndexScan.self,
            UnsupportedMessagesWrite.self
        ]
    )

    @OptionGroup var options: CobbleOptions
    /// Internal Permission-Host bulk SQLite scan used by `cobble search index` to stream Conversation lines fast.
    struct IndexScan: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "index-scan",
            abstract: "Stream Conversation text batches for Semantic Index sync.",
            shouldDisplay: false
        )

        @OptionGroup var options: CobbleOptions
        @Option(help: "Resume after this chat ROWID cursor.") var after: Int64 = 0
        @Option(help: "Maximum Conversations per batch.") var limit: Int = 400
        @Option(help: "ISO-8601 activity cutoff for incremental sync.") var since: String?
        @Option(help: "ISO-8601 slice window start for incremental sync.") var windowStart: String?

        var route: CommandRoute { .host(domain: CobbleMessagesDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let now = Date()
            let sinceDate = try since.map { try MessagesTimeParser.parse($0, now: now) }
            let windowDate = try windowStart.map { try MessagesTimeParser.parse($0, now: now) }
            let resolver = host?.contactResolver ?? .init()
            let batch = try SQLiteChatStore().scanConversationsForIndexing(
                afterRowID: after,
                limit: limit,
                since: sinceDate,
                windowStart: windowDate,
                contactResolver: resolver
            )
            return try renderPage(
                SmithPage(outcome: SmithOutcome(nextCursor: batch.nextCursor), results: batch.conversations)
            )
        }
    }
}

/// Register the `thread` subcommand backed by `MessagesThread` (named to avoid shadowing `Foundation.Thread`).
private struct ThreadRead: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "thread", abstract: MessagesThread.configuration.abstract
    )
    @OptionGroup var arguments: MessagesThread
    var options: CobbleOptions { arguments.options }
    func validate() throws { try arguments.validate() }
    var route: CommandRoute { .messagesRead(self, read) }
    var read: @Sendable (MessagesReadService) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        arguments.read
    }
}

struct MessagesWindowOptions: ParsableArguments {
    @Flag(help: "Leave out group Conversations.")
    var noGroups = false

    @Option(help: "Maximum Conversations per page.")
    var limit: Int?

    @Option(help: "Maximum Messages in the latest Turns (1...100, default: 50).")
    var maxTurnMessages: Int?

    func validate() throws {
        try MessagesPreviewOptions.validate(maxTurnMessages)
    }

    @Option(help: "Opaque nextCursor value from the previous page.")
    var cursor: String?
}

enum MessagesReadVerb: String, Sendable {
    case unread
    case recent
    case owe

    func read(
        _ service: MessagesReadService,
        options: MessagesReadOptions
    ) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        switch self {
        case .unread: try await service.unread(options)
        case .recent: try await service.recent(options)
        case .owe: try await service.owe(options)
        }
    }
}

struct MessagesUnread: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "unread",
        abstract: "Unread Conversations with their latest Turns."
    )

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    static let defaultView: OutputView = .summary
    var route: CommandRoute {
        let options = readOptions
        return .messagesRead(self) { try await Self.verb.read($0, options: options) }
    }
    @OptionGroup var window: MessagesWindowOptions

    func validate() throws { try window.validate() }

    static let verb = MessagesReadVerb.unread

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            limit: window.limit,
            maxTurnMessages: window.maxTurnMessages,
            cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
    }
}

struct MessagesRecent: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "recent",
        abstract: "Recent Conversations, read or unread (15 by default)."
    )

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    static let defaultView: OutputView = .summary
    var route: CommandRoute {
        let options = readOptions
        return .messagesRead(self) { try await Self.verb.read($0, options: options) }
    }
    @OptionGroup var window: MessagesWindowOptions

    func validate() throws { try window.validate() }

    @Option(help: "Only Conversations and Turns at or after this time (20m, 12h, 3d, 2w, YYYY-MM-DD, ISO-8601).")
    var since: String?

    @Option(help: "Only Conversations and Turns at or before this time.")
    var before: String?

    static let verb = MessagesReadVerb.recent

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            limit: window.limit,
            maxTurnMessages: window.maxTurnMessages,
            since: since,
            before: before,
            cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
    }
}

struct MessagesOwe: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "owe",
        abstract: "Conversations where someone else sent the newest Message (10 by default)."
    )

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    static let defaultView: OutputView = .summary
    var route: CommandRoute {
        let options = readOptions
        return .messagesRead(self) { try await Self.verb.read($0, options: options) }
    }
    @OptionGroup var window: MessagesWindowOptions

    func validate() throws { try window.validate() }

    static let verb = MessagesReadVerb.owe

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            limit: window.limit,
            maxTurnMessages: window.maxTurnMessages,
            cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
    }
}

enum MessagesPreviewOptions {
    static func validate(_ limit: Int?) throws {
        if let limit, !(1...100).contains(limit) {
            throw ValidationError("--max-turn-messages must be between 1 and 100.")
        }
    }
}
