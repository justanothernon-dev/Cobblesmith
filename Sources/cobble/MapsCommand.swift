import ArgumentParser
import CobbleMaps
import Foundation
import SmithCore

extension MapTransportMode: ExpressibleByArgument {}
extension MapSnapshotStyle: ExpressibleByArgument {}
extension MapImageFormat: ExpressibleByArgument {}

struct MapsCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "maps", abstract: "Find places, plan routes, and export Apple Maps imagery.",
        subcommands: [
            Search.self, Place.self, Geocode.self, Reverse.self, Directions.self,
            ETA.self, Snapshot.self, LookAround.self, Departures.self, Transit.self
        ]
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
        @OptionGroup var detail: CobbleViewOptions
        @Argument var query: String
        @Option(parsing: .unconditional, help: "Search near lat,lon, place:<id>, or an address.") var near: String?
        @Option(help: "Search radius in meters with --near (100...100000, default 5000).") var radius: Double?
        @Option(help: "Filter by cafe, restaurant, pharmacy, hospital, transit, parking, hotel, or park.")
        var category: String?
        @Option(help: "Maximum places to return (1...25).") var limit = 10

        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                var search = MapsService.SearchOptions()
                search.near = near
                search.radius = radius
                search.category = category
                search.limit = limit
                search.view = detail.view ?? .summary
                return try await renderPage(SmithPage(results: MapsService().search(query, options: search)))
            }
        }
    }

    struct Place: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Reload a place by its Apple Maps identifier.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Argument(help: "Apple Maps Place ID, with an optional place: prefix.") var id: String
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                try await renderPage(SmithPage(results: [MapsService().place(id, view: detail.view ?? .full)]))
            }
        }
    }

    struct Geocode: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Resolve a street address.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @Argument var address: String
        @Option(help: "Maximum matches to return (1...10).") var limit = 5
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let items = try await MapsService().geocode(address, limit: limit, view: detail.view ?? .summary)
                return try renderPage(SmithPage(results: items))
            }
        }
    }

    struct Reverse: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Find the address at latitude,longitude.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        // Negative latitudes start with a dash. Collect the positional token after parsing known options.
        @Argument(parsing: .allUnrecognized, help: ArgumentHelp(valueName: "lat,lon")) var coordinates: [String]
        @Option(help: "Maximum matches to return (1...10).") var limit = 5
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                guard coordinates.count == 1, let coordinate = coordinates.first,
                      !coordinate.hasPrefix("--"),
                      !coordinate.hasPrefix("-") || coordinate.contains(",") else {
                    throw SmithError(code: "usage_error", message: "Supply one latitude,longitude pair.",
                                     exitCode: .usageError)
                }
                let items = try await MapsService().reverseGeocode(
                    coordinate, limit: limit, view: detail.view ?? .summary)
                return try renderPage(SmithPage(results: items))
            }
        }
    }
}

extension MapsCLI {
    struct Journey: ParsableArguments {
        @Option(parsing: .unconditional, help: "Starting lat,lon, place:<id>, or address.") var origin: String
        @Option(parsing: .unconditional, help: "Destination lat,lon, place:<id>, or address.") var destination: String
        @Option(help: "Travel mode (default walk for directions, transit for ETA).") var mode: MapTransportMode?
        @Option(help: "ISO-8601 departure time. Mutually exclusive with --arrive-by.") var departAt: String?
        @Option(help: "ISO-8601 arrival time. Mutually exclusive with --depart-at.") var arriveBy: String?

        func options(defaultMode: MapTransportMode) throws -> MapRouteOptions {
            var options = MapRouteOptions(mode: mode ?? defaultMode)
            options.departureDate = try departAt.map(MapsCLI.timestamp)
            options.arrivalDate = try arriveBy.map(MapsCLI.timestamp)
            return options
        }
    }

    struct Directions: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Get walking, driving, or cycling directions.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var detail: CobbleViewOptions
        @OptionGroup var journey: Journey
        @Flag(help: "Include alternate routes when available.") var alternatives = false
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let routes = try await MapsService().directions(
                    origin: journey.origin, destination: journey.destination,
                    options: journey.options(defaultMode: .walk),
                    alternatives: alternatives, view: detail.view ?? .summary
                )
                return try renderPage(SmithPage(results: routes))
            }
        }
    }

    struct ETA: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "eta", abstract: "Estimate travel time.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var journey: Journey
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let eta = try await MapsService().eta(
                    origin: journey.origin, destination: journey.destination,
                    options: journey.options(defaultMode: .transit))
                return try renderPage(SmithPage(results: [eta]))
            }
        }
    }
}

extension MapsCLI {
    struct ImageOptions: ParsableArguments {
        @Option(help: "Destination image file.") var out: String
        @Option(help: "Image width before scaling (128...2048).") var width = 800
        @Option(help: "Image height before scaling (128...2048).") var height = 600
        @Option var format = MapImageFormat.jpeg
        @Flag(help: "Replace an existing image at the destination.") var overwrite = false
        var settings: MapImageOptions {
            var image = MapImageOptions(out: out)
            image.width = width
            image.height = height
            image.format = format
            image.overwrite = overwrite
            return image
        }
    }

    struct Snapshot: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export a map centered on a location.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var image: ImageOptions
        @Option(parsing: .unconditional) var center: String
        @Option(help: "Map span in meters (100...500000).") var spanMeters: Double = 800
        @Option(help: "Output pixel scale (1 or 2).") var scale = 2
        @Option var style = MapSnapshotStyle.standard
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let receipt = try await MapsService().snapshot(
                    center: center, options: image.settings,
                    spanMeters: spanMeters, scale: scale, style: style)
                return try renderPage(SmithPage(results: [receipt]))
            }
        }
    }

    struct LookAround: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export street-level imagery for a location.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var image: ImageOptions
        @Option(name: .customLong("at"), parsing: .unconditional) var location: String
        var route: CommandRoute {
            .local(domain: CobbleMapsDomain.descriptor) { _, _ in
                let receipt = try await MapsService().lookAround(at: location, options: image.settings)
                return try renderPage(SmithPage(results: [receipt]))
            }
        }
    }
}
