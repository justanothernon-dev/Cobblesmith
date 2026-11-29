import ArgumentParser
import Dispatch
import Foundation
import GrannyCore
import GrannyMessages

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
            UnsupportedMessagesWrite.self,
            StopHost.self,
            ServeWriteHost.self
        ]
    )

    @OptionGroup var options: GrannyOptions
}

/// Register the `thread` subcommand backed by `MessagesThread` (named to avoid shadowing `Foundation.Thread`).
private struct ThreadRead: MessagesExtendedReadCommand {
    static let configuration = CommandConfiguration(
        commandName: "thread", abstract: MessagesThread.configuration.abstract
    )
    @OptionGroup var arguments: MessagesThread
    var options: GrannyOptions { arguments.options }
    var read: @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<ConversationReadItem> {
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

    @Option(help: "Opaque meta.nextCursor value from the previous page.")
    var cursor: String?
}

enum MessagesReadVerb: String, Sendable {
    case unread
    case recent
    case owe

    func read(
        _ service: MessagesReadService,
        options: MessagesReadOptions
    ) async throws -> MessagesReadOutput<ConversationReadItem> {
        switch self {
        case .unread: try await service.unread(options)
        case .recent: try await service.recent(options)
        case .owe: try await service.owe(options)
        }
    }
}

protocol MessagesReadCommand: GrannyCommand {
    static var verb: MessagesReadVerb { get }
    var readOptions: MessagesReadOptions { get }
}

extension MessagesReadCommand {
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let verb = Self.verb
        let readOptions = readOptions
        let output = try MessagesAsyncBridge.run {
            let service = MessagesReadService(engine: LiveBeeperMessagesEngine())
            do {
                let output = try await verb.read(service, options: readOptions)
                await LiveBeeperMessagesEngine.shutdown()
                return output
            } catch {
                await LiveBeeperMessagesEngine.shutdown()
                throw error
            }
        }
        let meta = GrannyMeta(
            command: "messages \(Self.verb.rawValue)",
            version: GrannyCore.version,
            commit: GrannyCore.buildCommit,
            contactsAccess: output.meta.contactsAccess,
            partial: output.meta.partial,
            warnings: output.meta.warnings,
            nextCursor: output.meta.nextCursor,
            automatedHidden: output.meta.automatedHidden
        )
        let envelope = GrannyResponseEnvelope(meta: meta, results: output.results)
        let text = try GrannyJSON.encodeToString(envelope, preservingEmptyArraysFor: ["turns"])
        return PermissionHostOneShotResult(
            exitCode: output.exitCode.rawValue,
            stdout: Data((text + "\n").utf8),
            stderr: Data()
        )
    }
}

struct MessagesUnread: MessagesReadCommand {
    static let configuration = CommandConfiguration(
        commandName: "unread",
        abstract: "Unread Conversations with their latest Turns."
    )

    @OptionGroup var options: GrannyOptions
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
            cursor: window.cursor
        )
    }
}

struct MessagesRecent: MessagesReadCommand {
    static let configuration = CommandConfiguration(
        commandName: "recent",
        abstract: "Recent Conversations, read or unread (15 by default)."
    )

    @OptionGroup var options: GrannyOptions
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
            cursor: window.cursor
        )
    }
}

struct MessagesOwe: MessagesReadCommand {
    static let configuration = CommandConfiguration(
        commandName: "owe",
        abstract: "Conversations where someone else sent the newest Message (10 by default)."
    )

    @OptionGroup var options: GrannyOptions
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
            cursor: window.cursor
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
            throw GrannyError(code: "internal_error", message: "Messages read finished without a result.")
        }
        return try result.get()
    }
}
