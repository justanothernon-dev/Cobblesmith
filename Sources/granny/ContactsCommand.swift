import ArgumentParser
import Foundation
import GrannyContacts
import GrannyCore

struct ContactsCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "contacts",
        abstract: "Search, inspect, and safely manage Apple Contacts cards as JSON."
    )

    @OptionGroup var options: GrannyOptions
}
