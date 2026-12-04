import ArgumentParser
import Foundation
import SmithCore
import CobbleTranscription

struct Memos: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "memos",
        abstract: "Browse and export Apple Voice Memos.",
        subcommands: [List.self, Search.self, Transcript.self, Export.self]
    )

    struct Filters: ParsableArguments {
        @Option(help: "Folder name or numeric ID.")
        var folder: String?

        @Option(help: "Earliest recording date (ISO-8601 or YYYY-MM-DD in UTC).")
        var since: String?

        @Flag(help: "Show recordings in Recently Deleted.")
        var deleted = false

        @Option(help: "Maximum number of recordings to return.")
        var limit: Int?

        func validate() throws {
            _ = try filter()
        }

        func filter() throws -> VoiceMemoListFilter {
            if let limit, limit <= 0 {
                throw ValidationError("--limit must be positive.")
            }
            return VoiceMemoListFilter(
                folder: folder, since: try since.map(Self.parseSince), includeDeleted: deleted, limit: limit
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
        var route: CommandRoute { .host(rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let items = try await VoiceMemosService(store: LiveTSRPVoiceMemosStore()).list(filter: filters.filter())
            return try response(items, commandName: "memos.list")
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Search Voice Memos by title.")

        @Argument(help: "Text to find in recording titles.")
        var query: String

        @OptionGroup var filters: Filters
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            let items = try await service.search(query: query, filter: filters.filter())
            return try response(items, commandName: "memos.search")
        }
    }

    struct Transcript: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read an embedded Apple transcript.")

        @Argument(help: "Recording ID or UUID.")
        var id: String

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            return try await response([service.transcript(for: id)], commandName: "memos.transcript")
        }
    }

    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Copy a recording's original audio file.")

        @Argument(help: "Recording ID or UUID.")
        var id: String

        @Option(help: "Destination file or existing directory.")
        var out: String

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(rendered) }

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore())
            let destination = URL(fileURLWithPath: WarmHostInvocation.resolvePath(out, host: host))
            return try await response([service.exportAudio(for: id, to: destination)], commandName: "memos.export")
        }
    }
}
