import ArgumentParser
import CobblePhone
import Foundation
import SmithCore
import SmithIdentity

struct VoicemailCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "voicemail",
        abstract: "Read macOS Voicemails and Apple Embedded Transcripts passively through the Permission Host.",
        subcommands: [List.self, Get.self, Export.self, Stage.self]
    )

    static func service(
        mode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?
    ) -> VoicemailService {
        VoicemailService(
            environment: environment,
            executionMode: mode,
            contactResolver: host?.contactResolver ?? ContactResolver()
        )
    }

    /// Filter flags for `voicemail list`.
    struct VoicemailFilterOptions: ParsableArguments {
        @Option(help: "Sender Contact name or Handle.") var from: String?
        @Option(help: "Lower time bound (20m, 12h, 3d, 2w, today, YYYY-MM-DD, ISO-8601).") var since: String?
        @Option(help: "Upper time bound; a date-only value includes that day.") var before: String?
        @Option(name: .customLong("type"), help: "carrier, facetime-audio, or facetime-video.") var kind: String?
        @Option(help: "inbox, blocked, deleted, or all.") var mailbox: String = "inbox"
        @Flag(help: "Only unread Voicemails.") var unread = false
        @Option(help: "Page size (1-200).") var limit: Int = VoicemailSchemaConstants.defaultLimit
        @Option(help: "nextCursor from the previous page.") var cursor: String?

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
                cursor: try cursor.map(PhoneCursor.decode)
            )
        }
    }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List or search synced Voicemail records."
        )

        @Option(help: "Text to find in sender names, Handles, and transcripts.") var query: String?
        @Flag(help: "Fence transcript text as untrusted content.") var wrapUntrusted = false
        @OptionGroup var filters: VoicemailFilterOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host(domain: CobbleVoicemailDomain.descriptor) { mode, environment, host in
                let filter = try filters.makeFilter(now: Date())
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                if let query {
                    return try renderPage(service.search(query: query, filter: filter, wrapUntrusted: wrapUntrusted))
                }
                return try renderPage(service.list(filter))
            }
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "get",
            abstract: "Fetch one Voicemail record by canonical UUID."
        )

        @Argument(help: "Voicemail UUID.") var id: String
        @Flag(help: "Fence transcript text as untrusted content.") var wrapUntrusted = false
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host(domain: CobbleVoicemailDomain.descriptor) { mode, environment, host in
                let service = VoicemailCLI.service(mode: mode, environment: environment, host: host)
                return try renderPage(service.get(id: id, wrapUntrusted: wrapUntrusted))
            }
        }
    }
}

extension VoicemailCLI {
    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export a downloaded Voicemail audio file.")

        @Argument(help: "Voicemail UUID.") var id: String
        @Option(help: "Destination file or existing directory.") var out: String
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host(domain: CobbleVoicemailDomain.descriptor) { mode, environment, host in
                let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !out.contains("\0"), !out.split(separator: "/").contains("..") else {
                    throw PhoneErrors.usageError("Choose a direct local path for the Voicemail export.")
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
            .host(domain: CobbleVoicemailDomain.descriptor) { mode, environment, _ in
                let service = VoicemailStagingService(environment: environment, executionMode: mode)
                let staged = try service.stage(id: id)
                var result = try renderPage(SmithPage(results: [staged]))
                result.onDeliveryFailure = { Transcribe.removeStagingDirectory(staged.tempDir) }
                return result
            }
        }

        /// Ties private staged-audio lifetime to the caller's socket so even premature disconnects or SIGKILL clean up.
        static func registerStreamHandler(in registry: DomainRegistry = .shared) {
            guard var descriptor = registry.descriptor(for: "voicemail") else { return }
            descriptor.hostHooks.streamHandler = { request, context, _, emit in
                guard let id = Self.stageID(from: request.arguments) else { return nil }
                let environment = LiveSystemEnvironment(callerInteractiveTTYOverride: context.callerInteractiveTTY)
                let service = VoicemailStagingService(environment: environment, executionMode: .permissionHost)
                let staged = try service.stage(id: id)
                defer { Transcribe.removeStagingDirectory(staged.tempDir) }
                let payload = try SmithRenderer.renderList(SmithPage(results: [staged]))
                if let line = String(bytes: payload.stdout, encoding: .utf8)?.trimmingCharacters(in: .newlines) {
                    emit(line)
                }
                let hold = AsyncStream<Void> { _ in }
                for await _ in hold {}
                return 0
            }
            registry.register(descriptor)
        }

        private static func stageID(from arguments: [String]) -> String? {
            guard arguments.count >= 4,
                  arguments[0] == "phone",
                  arguments[1] == "voicemail",
                  arguments[2] == "stage" else { return nil }
            if arguments[3] == "--" { return arguments.count == 5 ? arguments[4] : nil }
            return arguments.count == 4 ? arguments[3] : nil
        }
    }
}
