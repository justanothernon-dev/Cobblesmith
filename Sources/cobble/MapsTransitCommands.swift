import ArgumentParser
import CobbleMaps
import SmithCore

extension TransitRoutingPreference: ExpressibleByArgument {}

extension MapsCLI {
    struct Departures: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List upcoming departures at a transit station.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Option(parsing: .unconditional, help: "Station name or place:<id>.") var station: String
        @Option(parsing: .unconditional, help: "Search near lat,lon, place:<id>, or an address.") var near: String?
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
                request.view = detail.view ?? .summary
                request.wrapUntrusted = wrapUntrusted
                return try await renderPage(MapsService().departures(request))
            }
        }
    }

    struct Transit: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Plan a door-to-door Transit Itinerary with Apple Maps.")
        @OptionGroup var options: CobbleOptions
        @Option(parsing: .unconditional, help: "Starting lat,lon, place:<id>, or address.") var origin: String
        @Option(parsing: .unconditional, help: "Destination lat,lon, place:<id>, or address.") var destination: String
        @Option(help: "ISO-8601 departure time. Mutually exclusive with --arrive-by.") var departAt: String?
        @Option(help: "ISO-8601 arrival time. Mutually exclusive with --depart-at.") var arriveBy: String?
        @Option(help: "Allowed transit modes: a comma-separated subset of bus,subway,rail,light_rail,ferry.")
        var modes: String?
        @Option(help: "Routing preference (less-walking or fewer-transfers).") var preference: TransitRoutingPreference?
        @Flag(help: "Include alternate itineraries when available.") var alternatives = false

        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                var request = MapsService.TransitOptions(origin: origin, destination: destination)
                request.departureDate = try departAt.map(MapsCLI.timestamp)
                request.arrivalDate = try arriveBy.map(MapsCLI.timestamp)
                request.modes = modes
                request.preference = preference
                request.alternatives = alternatives
                return try await renderPage(MapsService().transit(request))
            }
        }
    }
}
