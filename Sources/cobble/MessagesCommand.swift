import ArgumentParser
import Dispatch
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
            MarkRead.self, MarkUnread.self, Mute.self, Unmute.self, NotifyAnyway.self,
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

    @Option(help: "How far back Turns reach (for example 5d, 12h, yesterday, 2026-11-01). Default: 5d.")
    var contextSince: String?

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

    @Flag(help: "Include every unread Conversation, not only the latest 15 or those active within 5 days.")
    var all = false

    @Flag(help: "Hide Conversations whose only new activity is a Reaction (marked-unread ones always stay).")
    var skipReactionOnly = false

    @Flag(help: "Include automated senders.") var includeAutomated = false

    static let verb = MessagesReadVerb.unread

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            skipReactionOnly: skipReactionOnly,
            all: all,
            includeAutomated: includeAutomated,
            limit: window.limit,
            contextSince: window.contextSince,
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

    @Option(help: "Only Conversations and Turns at or after this time (20m, 12h, 3d, 2w, YYYY-MM-DD, ISO-8601).")
    var since: String?

    @Option(help: "Only Conversations and Turns at or before this time.")
    var before: String?

    @Flag(help: "Hide automated senders.") var noAutomated = false

    static let verb = MessagesReadVerb.recent

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            noAutomated: noAutomated,
            limit: window.limit,
            since: since,
            before: before,
            contextSince: window.contextSince,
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

    @Flag(help: "Keep short codes, toll-free numbers, and business senders.")
    var includeAutomated = false

    static let verb = MessagesReadVerb.owe

    var readOptions: MessagesReadOptions {
        MessagesReadOptions(
            noGroups: window.noGroups,
            includeAutomated: includeAutomated,
            limit: window.limit,
            contextSince: window.contextSince,
            cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
    }
}

/// Runs async Messages reads from the synchronous command path and waits for the result.
enum MessagesAsyncBridge {
    private final class ResultBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<Value, any Error>?

        func set(_ result: Result<Value, any Error>) {
            lock.withLock { stored = result }
        }

        func get() -> Result<Value, any Error>? {
            lock.withLock { stored }
        }
    }

    static func run<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) throws -> Value {
        let box = ResultBox<Value>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.set(.success(try await operation()))
            } catch {
                box.set(.failure(error))
            }
            done.signal()
        }
        // Beeper hops to the main actor (for example during dispose), so keep the main run loop serviced.
        if Foundation.Thread.isMainThread {
            while done.wait(timeout: .now()) == .timedOut {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
        } else {
            done.wait()
        }
        guard let result = box.get() else {
            throw SmithError(code: "internal_error", message: "Messages read finished without a result.")
        }
        return try result.get()
    }
}
