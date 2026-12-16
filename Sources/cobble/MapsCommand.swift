import ArgumentParser
import CobbleMaps
import Foundation
import SmithCore

extension MapTransportMode: ExpressibleByArgument {}

struct MapsCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "maps", abstract: "Find places, plan routes, and check Apple Maps transit.",
        subcommands: [Search.self, Get.self, Directions.self, Departures.self, LookAround.self]
    )

    static func timestamp(_ raw: String) throws -> Date {
        guard let value = raw.wholeMatch(of: Date.ISO8601FormatStyle())?.output else {
            throw SmithError(code: "usage_error", message: "Supply an ISO-8601 timestamp.", exitCode: .usageError)
        }
        return value
    }
}

extension MapsCLI {
    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Find places matching a query.")
        @OptionGroup var options: CobbleOptions
        @Argument var query: String
        @Option(parsing: .unconditional, help: "Search near a street address or place:<id>.") var near: String?
        @Option(help: "Search radius in miles with --near (0.1...100, default 3).") var radius: Double?
        @Option(help: "Maximum places to return (1...25).") var limit = 10

        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                var search = MapsService.SearchOptions()
                search.near = near
                search.radiusMiles = radius
                search.limit = limit
                return try await renderPage(SmithPage(results: MapsService().search(query, options: search)))
            }
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Get one place by its Apple Maps identifier.")
        @OptionGroup var options: CobbleOptions
        @Argument(help: "Apple Maps Place ID, with an optional place: prefix.") var id: String
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                try await renderPage(SmithPage(results: [MapsService().get(id)]))
            }
        }
    }
}

extension MapsCLI {
    struct Directions: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Get up to 3 transit, walking, driving, or cycling routes.")
        @OptionGroup var options: CobbleOptions
        @Option(parsing: .unconditional, help: "Starting street address or place:<id>.") var origin: String
        @Option(parsing: .unconditional, help: "Destination street address or place:<id>.") var destination: String
        @Option(help: "Travel mode.") var mode = MapTransportMode.transit
        @Option(help: "ISO-8601 departure time. Mutually exclusive with --arrive-by.") var departAt: String?
        @Option(help: "ISO-8601 arrival time. Mutually exclusive with --depart-at.") var arriveBy: String?

        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                var request = MapRouteOptions(mode: mode)
                request.departureDate = try departAt.map(MapsCLI.timestamp)
                request.arrivalDate = try arriveBy.map(MapsCLI.timestamp)
                let service = MapsService()
                if mode == .transit {
                    let routes = try await service.transit(origin: origin, destination: destination, options: request)
                    return try renderPage(SmithPage(results: routes))
                }
                let routes = try await service.directions(origin: origin, destination: destination, options: request)
                return try renderPage(SmithPage(results: routes))
            }
        }
    }

    struct LookAround: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export a street-level JPEG for a location.")
        @OptionGroup var options: CobbleOptions
        @Option(name: .customLong("at"), parsing: .unconditional, help: "Street address or place:<id>.")
        var location: String
        @Option(help: "Destination JPEG file (default: a new file under $TMPDIR/cobble-maps).") var out: String?
        @Flag(help: "Replace an existing image at the destination.") var overwrite = false
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let receipt = try await MapsService().lookAround(at: location, out: out, overwrite: overwrite)
                return try renderPage(SmithPage(results: [receipt]))
            }
        }
    }
}
