import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct MessagesGet: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: "Read one Conversation: its roster and latest Turns.",
        discussion: """
        Returns the latest 3 Turns, or every Turn inside a --since/--before window, at most 50 Messages per page; \
        follow nextCursor for older history.
        """
    )

    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        let query = getOptions
        return .messagesRead(self) { try await $0.get(query) }
    }

    @Argument(help: "Conversation ID, Handle, Contact Card name, or group title.")
    var target: String

    @Option(help: "Latest Turns per page, 1-50 (default: 3).")
    var limit: Int?

    @Option(help: "Only Messages at or after this time.")
    var since: String?

    @Option(help: "Only Messages before this time; a date includes that whole day.")
    var before: String?

    @Option(help: "Only Messages from me, others, or target (the resolved person).")
    var from: String?

    @Option(help: "Opaque nextCursor value from the previous page.")
    var cursor: String?

    func validate() throws {
        if let limit, !(1...50).contains(limit) { throw ValidationError("--limit must be between 1 and 50.") }
    }

    var getOptions: MessagesGetOptions {
        MessagesGetOptions(target: target, limit: limit, since: since, before: before, from: from, cursor: cursor)
    }
}

struct Search: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Search Message text across Conversations.")

    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        let query = searchOptions
        return .messagesRead(self) { try await $0.search(query) }
    }

    @Argument(help: "Case-insensitive text to find.")
    var query: String

    @Option(
        name: .customLong("in"),
        help: "Search within a Conversation ID, Handle, Contact Card name, or group title."
    )
    var inTarget: String?

    @Option(help: "Only Messages at or after this time.")
    var since: String?

    @Option(help: "Only Messages before this time; a date includes that whole day.")
    var before: String?

    @Option(help: "Only Messages from me, others, or target (with --in).")
    var from: String?

    @Flag(help: "Only Messages with attachments.")
    var mediaOnly = false

    @Option(help: "Results per page, 1-100 (default: 10).")
    var limit: Int?

    @Option(help: "Opaque nextCursor value from the previous page.")
    var cursor: String?

    func validate() throws {
        if let limit, !(1...100).contains(limit) { throw ValidationError("--limit must be between 1 and 100.") }
    }

    var searchOptions: MessagesSearchOptions {
        MessagesSearchOptions(
            query: query, inTarget: inTarget, from: from, since: since,
            before: before, mediaOnly: mediaOnly, limit: limit, cursor: cursor
        )
    }
}
