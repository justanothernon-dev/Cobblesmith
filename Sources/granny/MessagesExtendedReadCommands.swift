import ArgumentParser
import Foundation
import GrannyCore
import GrannyMessages

protocol MessagesExtendedReadCommand: GrannyCommand {
    associatedtype Item: Codable & Sendable & Equatable
    var read: @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<Item> { get }
}

extension MessagesExtendedReadCommand {
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let read = read
        let output = try MessagesAsyncBridge.run {
            let store = SQLiteChatStore()
            let engine = LiveBeeperMessagesEngine(chatStore: store, extendedHistory: true)
            let service = MessagesExtendedReadService(engine: engine, indexStore: store)
            do {
                let result = try await read(service)
                await LiveBeeperMessagesEngine.shutdown()
                return result
            } catch {
                await LiveBeeperMessagesEngine.shutdown()
                throw error
            }
        }
        let meta = GrannyMeta(
            command: output.meta.command, version: GrannyCore.version, commit: GrannyCore.buildCommit,
            contactsAccess: output.meta.contactsAccess, partial: output.meta.partial,
            partialFailure: output.meta.partialFailure, warnings: output.meta.warnings,
            nextCursor: output.meta.nextCursor, query: output.meta.query
        )
        let envelope = GrannyResponseEnvelope(meta: meta, results: output.results)
        let text = try GrannyJSON.encodeToString(envelope, preservingEmptyArraysFor: ["turns"])
        return PermissionHostOneShotResult(
            exitCode: output.exitCode.rawValue, stdout: Data((text + "\n").utf8), stderr: Data()
        )
    }
}

struct MessagesExtendedWindowOptions: ParsableArguments {
    @Option(help: "Include Messages at or after this time.")
    var since: String?

    @Option(help: "Include Messages at or before this time.")
    var before: String?

    @Option(help: "Filter by sender: me, others, or target.")
    var from: String?

    @Option(help: "Opaque meta.nextCursor value from the previous page.")
    var cursor: String?
}

// Capture only parsed Sendable values before handing the read to the async bridge.
struct MessagesThread: MessagesExtendedReadCommand {
    static let configuration = CommandConfiguration(abstract: "Read Turns in a Conversation.")

    @OptionGroup var options: GrannyOptions
    @OptionGroup var window: MessagesExtendedWindowOptions

    @Argument(help: "Conversation ID, Handle, or Contact Card name.")
    var target: String

    @Option(help: "Number of Messages to return.")
    var lines: Int?

    @Option(help: "How far back Turns reach (default: 5d for the latest Turns).")
    var contextSince: String?

    @Flag(help: "Return all Messages within the requested time bounds.")
    var all = false

    var read: @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<ConversationReadItem> {
        let query = MessagesThreadOptions(
            target: target, lines: lines, since: window.since, before: window.before,
            all: all, from: window.from, contextSince: contextSince, cursor: window.cursor
        )
        return { try await $0.thread(query) }
    }
}

struct Search: MessagesExtendedReadCommand {
    static let configuration = CommandConfiguration(abstract: "Search Message text across Conversations.")

    @OptionGroup var options: GrannyOptions
    @OptionGroup var window: MessagesExtendedWindowOptions

    @Argument(help: "Case-insensitive text to find.")
    var query: String

    @Option(name: .customLong("in"), help: "Search within a Conversation ID, Handle, or Contact Card name.")
    var inTarget: String?

    @Flag(help: "Include only Messages with attachments.")
    var mediaOnly = false

    @Option(help: "Maximum results per page (default: 10).")
    var limit: Int?

    var read: @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<SearchHitItem> {
        let query = MessagesSearchOptions(
            query: query, inTarget: inTarget, from: window.from, since: window.since,
            before: window.before, mediaOnly: mediaOnly, limit: limit, cursor: window.cursor
        )
        return { try await $0.search(query) }
    }
}

struct Who: MessagesExtendedReadCommand {
    static let configuration = CommandConfiguration(abstract: "Find Conversations for a Contact Card or Handle.")

    @OptionGroup var options: GrannyOptions

    @Argument(help: "Contact Card name or Handle.")
    var query: String

    var read: @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<WhoConversationItem> {
        let query = query
        return { try await $0.who(query: query) }
    }
}
