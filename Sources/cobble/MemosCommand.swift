import ArgumentParser
import CobbleVoiceMemos
import Foundation
import SmithCore

struct Memos: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "memos",
        abstract: "Browse and export Apple Voice Memos.",
        subcommands: [List.self, Search.self, Transcript.self, Export.self, Stage.self]
    )

    struct Filters: ParsableArguments {
        static let defaultView: OutputView = .summary

        @Option(help: "Folder name or numeric ID.")
        var folder: String?

        @Option(help: "Earliest recording date (ISO-8601 or YYYY-MM-DD in UTC).")
        var since: String?

        @Flag(help: "Show recordings in Recently Deleted.")
        var deleted = false

        @Option(help: "Maximum number of recordings to return.")
        var limit = VoiceMemoListFilter.defaultLimit

        @Flag(help: "Return all matching recordings without a limit.")
        var all = false

        @OptionGroup var viewOptions: CobbleViewOptions

        func validate() throws {
            _ = try filter()
        }

        func filter() throws -> VoiceMemoListFilter {
            guard limit > 0 else {
                throw ValidationError("--limit must be positive.")
            }
            return VoiceMemoListFilter(
                folder: folder, since: try since.map(Self.parseSince), includeDeleted: deleted,
                limit: limit, all: all, view: viewOptions.view ?? Self.defaultView
            )
        }

        private static func parseSince(_ value: String) throws -> Date {
            let invalid = ValidationError("--since must be an ISO-8601 timestamp or YYYY-MM-DD date.")
            let day = String(value.prefix(10))
            let calendar = ISO8601DateFormatter()
            calendar.formatOptions = [.withFullDate]
            guard let date = calendar.date(from: day), calendar.string(from: date) == day else { throw invalid }
            if value == day { return date }

            let timestamp = #/
                [0-9]{4}-[0-9]{2}-[0-9]{2}T
                (?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?
                (?:Z|[+-](?:[01][0-9]|2[0-3]):?[0-5][0-9])
                /#
            guard value.wholeMatch(of: timestamp) != nil else { throw invalid }
            calendar.formatOptions = value.contains(".")
                ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            guard let result = calendar.date(from: value) else { throw invalid }
            return result
        }
    }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Voice Memos.")

        @OptionGroup var filters: Filters
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleMemosDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let items = try await VoiceMemosService(store: LiveTSRPVoiceMemosStore()).list(filter: filters.filter())
            return try renderPage(SmithPage(results: items))
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Search Voice Memos by title.")

        @Argument(help: "Text to find in recording titles.")
        var query: String

        @OptionGroup var filters: Filters
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleMemosDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            let items = try await service.search(query: query, filter: filters.filter())
            return try renderPage(SmithPage(results: items))
        }
    }

    struct Transcript: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read an embedded Apple transcript.")
        static let defaultView: OutputView = .full

        @Argument(help: "Recording ID or UUID.")
        var id: String

        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleMemosDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            let transcript = try await service.transcript(for: id, view: viewOptions.view ?? Self.defaultView)
            return try renderPage(SmithPage(results: [transcript]))
        }
    }

    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Copy a recording's original audio file.")

        @Argument(help: "Recording ID or UUID.")
        var id: String

        @Option(help: "Destination file or existing directory.")
        var out: String

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleMemosDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            let destination = URL(fileURLWithPath: WarmHostInvocation.resolvePath(out, host: host))
            let receipt = try await service.exportAudio(for: id, to: destination)
            return try renderPage(SmithPage(results: [receipt]))
        }
    }

    /// Internal hand-off for `cobble transcribe --memo`: the Permission Host copies the recording's audio
    /// into an owner-only temporary directory, and the caller removes that directory when it is done.
    struct Stage: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Stage a recording's audio for cobble transcribe.", shouldDisplay: false
        )

        @Argument(help: "Recording ID, UUID, or title query.")
        var id: String

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleMemosDomain.descriptor, rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let staged = try await VoiceMemoStagingService(store: LiveTSRPVoiceMemosStore()).stage(matching: id)
            return try renderPage(SmithPage(results: [staged]))
        }
    }
}
