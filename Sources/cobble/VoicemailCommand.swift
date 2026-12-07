import ArgumentParser
import CobblePhone
import Foundation
import SmithCore
import SmithIdentity

struct VoicemailCLI: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "voicemail",
        abstract: "Read macOS Voicemails and Apple Embedded Transcripts passively through the Permission Host.",
        subcommands: [List.self, Search.self, Get.self, Transcript.self, Export.self, Stage.self]
    )

    @OptionGroup var options: CobbleOptions

    var route: CommandRoute { .local { _, _ in try renderPage(SmithPage(results: [VoicemailItem]())) } }

    static func service(
        mode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?
    ) -> VoicemailService {
        VoicemailService(
            environment: environment,
            executionMode: mode,
            contactResolver: host?.contactResolver ?? ContactResolver()
        )
    }

    /// Filter flags shared by `list` and `search`.
    struct FilterInput {
        let from: String?
        let since: String?
        let before: String?
        let kind: String?
        let mailbox: String
        let unread: Bool
        let limit: Int
        let cursor: String?
        let view: OutputView

        func makeFilter(now: Date) throws -> VoicemailListFilter {
            let kinds: [String: VoicemailKind] = [
                "carrier": .carrier, "facetime-audio": .facetimeAudio, "facetime-video": .facetimeVideo
            ]
            let parsedKind = try kind.map { raw -> VoicemailKind in
                guard let value = kinds[raw.lowercased()] else {
                    throw PhoneErrors.usageError(
                        "Invalid --type value '\(raw)'.", hint: "Use one of: carrier, facetime-audio, facetime-video."
                    )
                }
                return value
            }
            guard let parsedMailbox = VoicemailMailboxFilter(rawValue: mailbox.lowercased()) else {
                throw PhoneErrors.usageError(
                    "Invalid --mailbox value '\(mailbox)'.", hint: "Use one of: inbox, blocked, deleted, all."
                )
            }
            return VoicemailListFilter(
                from: from?.trimmingCharacters(in: .whitespacesAndNewlines),
                since: try since.map { try SmithTimeParser.parse($0, now: now) },
                before: try before.map { try SmithTimeParser.parseUpperBound($0, now: now) },
                kind: parsedKind,
                mailbox: parsedMailbox,
                unreadOnly: unread,
                limit: limit,
                cursor: try cursor.map(PhoneCursor.decode),
                view: view
            )
        }
    }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List synced Voicemail records."
        )
        static let defaultView: OutputView = .summary

        @Option(help: "Sender Contact name or Handle.") var from: String?
        @Option(help: "Lower time bound (20m, 12h, 3d, 2w, today, YYYY-MM-DD, ISO-8601).") var since: String?
        @Option(help: "Upper time bound; a date-only value includes that day.") var before: String?
        @Option(name: .customLong("type"), help: "carrier, facetime-audio, or facetime-video.") var kind: String?
        @Option(help: "inbox, blocked, deleted, or all.") var mailbox: String = "inbox"
        @Flag(help: "Only unread Voicemails.") var unread = false
        @Option(help: "Page size (1-200).") var limit: Int = VoicemailSchemaConstants.defaultLimit
        @Option(help: "nextCursor from the previous page.") var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let filter = try FilterInput(
                    from: from, since: since, before: before, kind: kind, mailbox: mailbox, unread: unread,
                    limit: limit, cursor: cursor, view: viewOptions.view ?? Self.defaultView
                ).makeFilter(now: Date())
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                return try renderPage(service.list(filter))
            }
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search Voicemail senders and Apple Embedded Transcripts within bounded scan budgets."
        )
        static let defaultView: OutputView = .summary

        @Argument(help: "Text to find in sender names, Handles, and transcripts.") var query: String
        @Option(help: "Sender Contact name or Handle.") var from: String?
        @Option(help: "Lower time bound (20m, 12h, 3d, 2w, today, YYYY-MM-DD, ISO-8601).") var since: String?
        @Option(help: "Upper time bound; a date-only value includes that day.") var before: String?
        @Option(name: .customLong("type"), help: "carrier, facetime-audio, or facetime-video.") var kind: String?
        @Option(help: "inbox, blocked, deleted, or all.") var mailbox: String = "inbox"
        @Flag(help: "Only unread Voicemails.") var unread = false
        @Flag(help: "Fence transcript text as untrusted content.") var wrapUntrusted = false
        @Option(help: "Page size (1-200).") var limit: Int = VoicemailSchemaConstants.defaultLimit
        @Option(help: "nextCursor from the previous page.") var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let filter = try FilterInput(
                    from: from, since: since, before: before, kind: kind, mailbox: mailbox, unread: unread,
                    limit: limit, cursor: cursor, view: viewOptions.view ?? Self.defaultView
                ).makeFilter(now: Date())
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                return try renderPage(service.search(query: query, filter: filter, wrapUntrusted: wrapUntrusted))
            }
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "get",
            abstract: "Fetch one Voicemail record by canonical UUID."
        )
        static let defaultView: OutputView = .full

        @Argument(help: "Voicemail UUID.") var id: String
        @Flag(help: "Fence transcript text as untrusted content.") var wrapUntrusted = false
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                let view = viewOptions.view ?? Self.defaultView
                return try renderPage(service.get(id: id, view: view, wrapUntrusted: wrapUntrusted))
            }
        }
    }

    struct Transcript: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "transcript",
            abstract: "Read a Voicemail's Apple Embedded Transcript."
        )
        static let defaultView: OutputView = .full

        @Argument(help: "Voicemail UUID.") var id: String
        @Flag(help: "Fence transcript text as untrusted content.") var wrapUntrusted = false
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                let view = viewOptions.view ?? Self.defaultView
                return try renderPage(service.transcript(id: id, view: view, wrapUntrusted: wrapUntrusted))
            }
        }
    }
}

extension VoicemailCLI {
    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export a downloaded Voicemail audio file.")
        static let defaultView: OutputView = .summary

        @Argument(help: "Voicemail UUID.") var id: String
        @Option(help: "Destination file or existing directory.") var out: String
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                guard !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !out.contains("\0"), !out.split(separator: "/").contains("..") else {
                    throw SmithPathSafetyErrorPolicy.standard.invalidPath("Export needs a direct destination path.")
                }
                let path = WarmHostInvocation.resolvePath(out, host: host)
                let exporter = VoicemailAssetExporter(environment: environment, executionMode: mode)
                let receipt = try exporter.export(id: id, to: URL(fileURLWithPath: path))
                return try renderPage(SmithPage(extras: PhoneOutcomeExtras(), results: [receipt]))
            }
        }
    }

    struct Stage: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stage Voicemail audio for transcription.", shouldDisplay: false
        )
        @Argument(help: "Voicemail UUID.") var id: String
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, _ in
                let service = VoicemailStagingService(environment: environment, executionMode: mode)
                return try renderPage(SmithPage(results: [service.stage(id: id)]))
            }
        }
    }
}
