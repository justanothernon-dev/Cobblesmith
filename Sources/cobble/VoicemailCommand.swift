import ArgumentParser
import CobblePhone
import Foundation
import SmithCore

struct VoicemailCLI: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "voicemail",
        abstract: "Read macOS Voicemails and Apple Embedded Transcripts passively through the Permission Host.",
        subcommands: [List.self, Search.self, Get.self, Transcript.self]
    )

    @OptionGroup var options: CobbleOptions

    var route: CommandRoute { .local { _, _ in try renderPage(SmithPage(results: [VoicemailItem]())) } }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List synced Voicemail records."
        )
        static let defaultView: OutputView = .summary

        @Option var from: String?
        @Option var since: String?
        @Option var before: String?
        @Option(name: .customLong("type")) var kind: String?
        @Option var mailbox: String = "inbox"
        @Flag var unread = false
        @Option var limit: Int = VoicemailSchemaConstants.defaultLimit
        @Option var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in throw SmithError(code: "unimplemented", message: "VoicemailCLI.List stub") }
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search Voicemail senders and Apple Embedded Transcripts within bounded scan budgets."
        )
        static let defaultView: OutputView = .summary

        @Argument var query: String
        @Option var from: String?
        @Option var since: String?
        @Option var before: String?
        @Option(name: .customLong("type")) var kind: String?
        @Option var mailbox: String = "inbox"
        @Flag var unread = false
        @Flag var wrapUntrusted = false
        @Option var limit: Int = VoicemailSchemaConstants.defaultLimit
        @Option var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in throw SmithError(code: "unimplemented", message: "VoicemailCLI.Search stub") }
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "get",
            abstract: "Fetch one Voicemail record by canonical UUID."
        )
        static let defaultView: OutputView = .full

        @Argument var id: String
        @Flag var wrapUntrusted = false
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in throw SmithError(code: "unimplemented", message: "VoicemailCLI.Get stub") }
        }
    }

    struct Transcript: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "transcript",
            abstract: "Read a Voicemail's Apple Embedded Transcript."
        )
        static let defaultView: OutputView = .full

        @Argument var id: String
        @Flag var wrapUntrusted = false
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in throw SmithError(code: "unimplemented", message: "VoicemailCLI.Transcript stub") }
        }
    }
}
