import ArgumentParser
import CobbleMaps
import SmithCore

extension MapsCLI {
    struct Departures: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List upcoming departures at a transit station.")
        @OptionGroup var options: CobbleOptions
        @Option(help: "Station name or place:<id>.") var station: String
        @Option(parsing: .unconditional, help: "Search near a street address or place:<id>.") var near: String?
        @Option(help: "Match this line name, ignoring case.") var line: String?
        @Option(help: "Match text in the direction or headsign, ignoring case.") var direction: String?
        @Option(help: "Maximum departures to return (1...50).") var limit = 10
        @Flag(help: "Fence untrusted incident text.") var wrapUntrusted = false

        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                var request = MapsService.DeparturesOptions(station: station)
                request.near = near
                request.line = line
                request.direction = direction
                request.limit = limit
                request.wrapUntrusted = wrapUntrusted
                return try await renderPage(MapsService().departures(request))
            }
        }
    }
}
