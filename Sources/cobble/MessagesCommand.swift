import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct Messages: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "messages",
        abstract: "Read and update Apple Messages Conversations as JSON.",
        subcommands: [
            MessagesList.self, MessagesGet.self, Search.self, Watch.self,
            Send.self, New.self, React.self, Edit.self, Unsend.self, Update.self, LoadAttachment.self,
            IndexScan.self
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
        @Option(help: "Resume after this chat or message cursor.") var after: String?
        @Option(help: "Maximum Conversations per batch.") var limit: Int = 400
        @Option(help: "Soft JSON byte budget per batch.")
        var maxBytes: Int = SQLiteChatStore.defaultSemanticScanMaxBytes
        @Option(help: "ISO-8601 activity cutoff for incremental sync.") var since: String?
        @Option(help: "ISO-8601 slice window start for incremental sync.") var windowStart: String?

        var route: CommandRoute { .host(domain: CobbleMessagesDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let now = Date()
            let cursor = try MessagesSemanticScanCursor.parse(after)
            let sinceDate = try since.map { try SmithTimeParser.parse($0, now: now) }
            let windowDate = try windowStart.map { try SmithTimeParser.parse($0, now: now) }
            let resolver = host?.contactResolver ?? .init()
            let batch = try SQLiteChatStore().scanConversationsForIndexing(
                cursor: cursor,
                limit: limit,
                since: sinceDate,
                windowStart: windowDate,
                contactResolver: resolver,
                maxBytes: maxBytes
            )
            return try renderPage(
                SmithPage(
                    outcome: SmithOutcome(nextCursor: batch.nextCursor, warnings: batch.warnings),
                    results: batch.conversations
                )
            )
        }
    }
}

struct MessagesList: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Conversations newest first, each with its latest Turns (15 by default).",
        discussion: """
        Filters combine. --unread: unread or marked unread. --owe: someone else sent the last Message in the \
        window (automated 1:1 senders such as short codes are skipped and counted in warnings). --with: \
        Conversations, direct or group, that include this Handle or Contact Card. Times: --since is inclusive, \
        --before exclusive, and a date-only --before includes that whole day.
        """
    )

    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        let query = listOptions
        return .messagesRead(self) { try await $0.list(query) }
    }

    @Flag(help: "Only unread or marked-unread Conversations.")
    var unread = false

    @Flag(help: "Only Conversations where someone else sent the last Message.")
    var owe = false

    @Option(name: .customLong("with"), help: "Only Conversations that include this Handle or Contact Card name.")
    var person: String?

    @Option(help: "Only activity at or after this time (20m, 12h, 3d, 2w, today, YYYY-MM-DD, ISO-8601).")
    var since: String?

    @Option(help: "Only activity before this time; a date includes that whole day.")
    var before: String?

    @Flag(help: "Leave out group Conversations.")
    var noGroups = false

    @Option(help: "Conversations per page, 1-100 (default: 15).")
    var limit: Int?

    @Option(help: "Opaque nextCursor value from the previous page.")
    var cursor: String?

    func validate() throws {
        if let limit, !(1...100).contains(limit) { throw ValidationError("--limit must be between 1 and 100.") }
    }

    var listOptions: MessagesListOptions {
        MessagesListOptions(
            unread: unread, owe: owe, with: person, noGroups: noGroups, limit: limit,
            since: since, before: before, cursor: cursor
        )
    }
}
