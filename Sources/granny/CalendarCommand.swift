import ArgumentParser
import Foundation
import GrannyCalendar
import GrannyCore

struct CalendarCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "calendar",
        abstract: "Read and manage Apple Calendar Events as JSON."
    )

    @OptionGroup var options: GrannyOptions
}
