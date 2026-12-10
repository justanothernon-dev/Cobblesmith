import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct MessagesExtendedWindowOptions: ParsableArguments {
    @Option(help: "Include Messages at or after this time.")
    var since: String?

    @Option(help: "Include Messages at or before this time.")
    var before: String?

    @Option(help: "Filter by sender: me, others, or target.")
    var from: String?

    @Option(help: "Opaque nextCursor value from the previous page.")
    var cursor: String?
}

/// The `thread` subcommand (named to avoid shadowing `Foundation.Thread`).
struct MessagesThread: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "thread", abstract: "Read Turns in a Conversation.")
    static let defaultView: OutputView = .full

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute { .messagesRead(self, read) }
    @OptionGroup var window: MessagesExtendedWindowOptions

    @Argument(help: "Conversation ID, Handle, Contact Card name, or group title.")
    var target: String

    @Option(help: "Number of Messages to return.")
    var lines: Int?

    /// Hidden synonym for `--lines`: callers reach for `--limit` from the list verbs.
    @Option(name: .customLong("limit"), help: .hidden)
    var limitAlias: Int?

    @Option(help: "Maximum Messages in the latest Turns (1...100, default: 50).")
    var maxTurnMessages: Int?

    @Flag(help: "Return all Messages within the requested time bounds.")
    var all = false

    func validate() throws {
        if !all && lines == nil && limitAlias == nil { try MessagesPreviewOptions.validate(maxTurnMessages) }
        if lines != nil && limitAlias != nil { throw ValidationError("Pass --lines or --limit, not both.") }
    }

    var read: @Sendable (MessagesReadService) async throws -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        let query = MessagesThreadOptions(
            target: target, lines: lines ?? limitAlias, maxTurnMessages: maxTurnMessages,
            since: window.since, before: window.before,
            all: all, from: window.from, cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
        return { try await $0.thread(query) }
    }
}

struct Search: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Search Message text across Conversations.")
    static let defaultView: OutputView = .summary

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute { .messagesRead(self, read) }
    @OptionGroup var window: MessagesExtendedWindowOptions

    @Argument(help: "Case-insensitive text to find.")
    var query: String

    @Option(
        name: .customLong("in"),
        help: "Search within a Conversation ID, Handle, Contact Card name, or group title."
    )
    var inTarget: String?

    @Flag(help: "Include only Messages with attachments.")
    var mediaOnly = false

    @Option(help: "Maximum results per page (default: 10).")
    var limit: Int?

    var read: @Sendable (MessagesReadService) async throws -> SmithPage<MessagesOutcomeExtras, SearchHitItem> {
        let query = MessagesSearchOptions(
            query: query, inTarget: inTarget, from: window.from, since: window.since,
            before: window.before, mediaOnly: mediaOnly, limit: limit, cursor: window.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
        return { try await $0.search(query) }
    }
}

struct Who: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Find Conversations for a Contact Card or Handle.")
    static let defaultView: OutputView = .summary

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    var route: CommandRoute { .messagesRead(self, read) }

    @Argument(help: "Contact Card name or Handle.")
    var query: String

    var read: @Sendable (MessagesReadService) async throws -> SmithPage<MessagesOutcomeExtras, WhoConversationItem> {
        let query = query
        let view = viewOptions.view ?? Self.defaultView
        return { try await $0.who(query: query, view: view) }
    }
}
