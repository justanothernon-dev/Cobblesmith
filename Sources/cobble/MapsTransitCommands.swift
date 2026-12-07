import ArgumentParser
import CobbleMaps
import Foundation
import SmithCore

extension MTASystem: ExpressibleByArgument {}
extension MTAAlertSystem: ExpressibleByArgument {}
extension MTADirectionFilter: ExpressibleByArgument {}
extension TransitRoutingPreference: ExpressibleByArgument {}

extension MapsCLI {
    struct MTA: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "mta", abstract: "Read live NYC Subway, LIRR, and Metro-North arrivals and alerts.",
            subcommands: [Arrivals.self, Alerts.self]
        )
    }

    struct Transit: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Plan a door-to-door Transit Itinerary with Google Routes (maps:paid).")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Option(parsing: .unconditional, help: "Starting lat,lon, place:<id>, or address.") var origin: String
        @Option(parsing: .unconditional, help: "Destination lat,lon, place:<id>, or address.") var destination: String
        @Option(help: "ISO-8601 departure time. Mutually exclusive with --arrive-by.") var departAt: String?
        @Option(help: "ISO-8601 arrival time. Mutually exclusive with --depart-at.") var arriveBy: String?
        @Option(help: "Allowed transit modes: a comma-separated subset of bus,subway,train,light_rail,rail.")
        var modes: String?
        @Option(help: "Routing preference (less-walking or fewer-transfers).") var preference: TransitRoutingPreference?
        @Flag(help: "Include alternate itineraries when available.") var alternatives = false

        var route: CommandRoute {
            var route = CommandRoute.local { _, _ in
                var request = GoogleRoutesService.Options(origin: origin, destination: destination)
                request.departureDate = try departAt.map(MapsCLI.timestamp)
                request.arrivalDate = try arriveBy.map(MapsCLI.timestamp)
                request.modes = modes
                request.preference = preference
                request.alternatives = alternatives
                request.view = detail.view ?? .summary
                return try await renderPage(GoogleRoutesService().transit(request))
            }
            // Paid Google Routes calls sit one rung above the free maps:r commands.
            route.scopeLevel = "paid"
            return route
        }
    }
}

extension MapsCLI.MTA {
    struct Arrivals: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List upcoming trains at a stop or station.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Option(help: "Stop ID or station name.") var stop: String
        @Option(help: "Transit system (subway, lirr, or mnr).") var system = MTASystem.subway
        @Option(help: "Only this line, such as A.") var line: String?
        @Option(help: "north or south for subway; inbound or outbound for lirr and mnr.")
        var direction = MTADirectionFilter.all
        @Option(help: "Maximum arrivals to return (1...50).") var limit = 10
        @Flag(help: "Download fresh static stop data before the lookup.") var refreshStops = false

        var route: CommandRoute {
            .local { _, _ in
                var request = MTAService.ArrivalsOptions(stop: stop)
                request.system = system
                request.line = line
                request.direction = direction
                request.limit = limit
                request.refreshStops = refreshStops
                request.view = detail.view ?? .summary
                return try await renderPage(MTAService().arrivals(request))
            }
        }
    }

    struct Alerts: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List service alerts.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Option(help: "Transit system (subway, lirr, mnr, or all).") var system = MTAAlertSystem.subway
        @Option(parsing: .singleValue, help: "Only these lines; repeat the flag or separate with commas.")
        var line: [String] = []
        @Flag(inversion: .prefixedNo, help: "Only alerts in effect now.") var activeOnly = true
        @Option(help: "Maximum alerts to return (1...100).") var limit = 25
        @Flag(help: "Fence the untrusted alert header and description.") var wrapUntrusted = false

        var route: CommandRoute {
            .local { _, _ in
                var request = MTAService.AlertsOptions()
                request.system = system
                request.lines = line
                request.activeOnly = activeOnly
                request.limit = limit
                request.wrapUntrusted = wrapUntrusted
                request.view = detail.view ?? .summary
                return try await renderPage(MTAService().alerts(request))
            }
        }
    }
}
