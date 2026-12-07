import ArgumentParser
import CobblePhone
import Foundation
import SmithCore

struct CallsCLI: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "calls",
        abstract: "Read macOS Call History passively through the Permission Host.",
        subcommands: [List.self, Get.self]
    )

    @OptionGroup var options: CobbleOptions

    var route: CommandRoute { .local { _, _ in try renderPage(SmithPage(results: [CallRecordItem]())) } }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List recent Call History records."
        )
        static let defaultView: OutputView = .summary

        @Option var direction: String?
        @Option var service: String?
        @Option var media: String?
        @Option var contact: String?
        @Option var since: String?
        @Option var before: String?
        @Flag var unread = false
        @Option var limit: Int = CallsSchemaConstants.defaultLimit
        @Option var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in
                throw SmithError(code: "unimplemented", message: "CallsCLI.List stub")
            }
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "get",
            abstract: "Fetch one Call History record by ID."
        )
        static let defaultView: OutputView = .full

        @Argument var id: String
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { _, _, _ in
                throw SmithError(code: "unimplemented", message: "CallsCLI.Get stub")
            }
        }
    }
}
