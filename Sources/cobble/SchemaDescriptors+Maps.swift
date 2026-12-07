import CobbleMaps
import SmithCore

extension SchemaCatalog {
    static var mapsTargets: [SchemaTargetDescriptor] { mapKitTargets + mapsTransitTargets }

    private static var mapKitTargets: [SchemaTargetDescriptor] {
        ["search", "place", "geocode", "reverse", "directions", "eta", "snapshot", "look-around"].map { verb in
            let id = "maps.\(verb)"
            let title = "cobble maps \(verb) Output"
            return SchemaTargetDescriptor(
                id: id, kind: "command", title: title,
                defaultView: verb == "place" ? .full : .summary
            ) { view in
                SchemaBuilder.listResponse(
                    id: id, title: title, description: "Apple Maps \(verb) results.",
                    item: mapsItem(verb, view: view))
            }
        }
    }

    private static func mapsItem(_ verb: String, view: OutputView) -> JSONValue {
        typealias Schema = SchemaBuilder
        let string = Schema.string()
        let integer = Schema.integer()
        let coordinate = Schema.object(
            properties: ["lat": Schema.number(), "lon": Schema.number()],
            required: ["lat", "lon"], additionalProperties: .bool(false))
        var fields: [String: JSONValue]
        var required: [String]
        switch verb {
        case "snapshot", "look-around":
            fields = [
                "path": string, "format": Schema.string(enumValues: ["jpeg", "png"]), "widthPx": integer,
                "heightPx": integer, "bytes": integer, "center": coordinate
            ]
            if verb == "snapshot" {
                fields["spanMeters"] = Schema.number()
                fields["style"] = Schema.string(enumValues: MapSnapshotStyle.allCases.map(\.rawValue))
            }
            required = fields.keys.sorted()
        case "directions", "eta":
            return mapsRoute(verb, view: view, coordinate: coordinate)
        default:
            fields = [
                "id": string, "name": string, "category": string, "coordinate": coordinate,
                "shortAddress": string, "cityWithContext": string, "distanceMeters": integer
            ]
            required = ["coordinate"]
            if view == .full {
                for key in ["fullAddress", "cityName", "regionName", "regionCode", "phone", "url", "timeZone"] {
                    fields[key] = string
                }
                fields["alternateIds"] = Schema.array(items: string)
            }
        }
        return Schema.object(properties: fields, required: required, additionalProperties: .bool(false))
    }

    private static func mapsRoute(_ verb: String, view: OutputView, coordinate: JSONValue) -> JSONValue {
        typealias Schema = SchemaBuilder
        let integer = Schema.integer()
        let string = Schema.string()
        let endpoint = Schema.object(
            properties: ["coordinate": coordinate, "name": string, "id": string],
            required: ["coordinate"], additionalProperties: .bool(false))
        let modes = MapTransportMode.allCases.filter { verb == "eta" || $0 != .transit }
        var fields = [
            "origin": endpoint, "destination": endpoint,
            "mode": Schema.string(enumValues: modes.map(\.rawValue)),
            "distanceMeters": integer, "expectedTravelSeconds": integer
        ]
        var required = fields.keys.sorted()
        if verb == "eta" {
            fields["expectedDepartureDate"] = string
            fields["expectedArrivalDate"] = string
        } else {
            fields["name"] = string
            fields["advisoryNotices"] = Schema.array(items: string)
            var step = ["instruction": string, "notice": string, "distanceMeters": integer]
            if view == .full { step["transportType"] = string }
            fields["steps"] = Schema.array(
                items: Schema.object(
                    properties: step, required: ["instruction", "distanceMeters"],
                    additionalProperties: .bool(false)))
            required.append("steps")
        }
        return Schema.object(properties: fields, required: required, additionalProperties: .bool(false))
    }
}

extension SchemaCatalog {
    private static var mapsTransitTargets: [SchemaTargetDescriptor] {
        typealias Schema = SchemaBuilder
        let feedExtras = [
            "feedTimestamp": Schema.string("When the oldest Transit Feed read was generated."),
            "cacheAgeSeconds": Schema.integer("Seconds since a cached Transit Feed was fetched.")
        ]
        let provider = ["provider": Schema.string(enumValues: ["google_routes_v2"])]
        func target(
            _ id: String, _ extras: [String: JSONValue], _ item: @escaping @Sendable (OutputView) -> JSONValue
        ) -> SchemaTargetDescriptor {
            let title = "cobble \(id.replacingOccurrences(of: ".", with: " ")) Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: .summary) { view in
                Schema.listResponse(
                    id: id, title: title, description: "Transit results (\(view.rawValue) view).",
                    outcomeExtras: extras, item: item(view))
            }
        }
        return [
            target("maps.mta.arrivals", feedExtras, mtaArrivalItem),
            target("maps.mta.alerts", feedExtras, mtaAlertItem),
            target("maps.transit", provider) { _ in transitItem() }
        ]
    }

    private static func mtaArrivalItem(view: OutputView) -> JSONValue {
        typealias Schema = SchemaBuilder
        let string = Schema.string()
        var fields = [
            "routeId": string, "stopId": string, "stopName": string, "tripId": string,
            "direction": Schema.string(enumValues: ["north", "south", "inbound", "outbound", "unknown"]),
            "arrivalTime": string, "minutesAway": Schema.integer(), "assignedTrack": string
        ]
        if view == .full { fields["trainStatus"] = string }
        return Schema.object(
            properties: fields, required: ["routeId", "stopId", "direction", "arrivalTime", "minutesAway", "tripId"],
            additionalProperties: .bool(false))
    }

    private static func mtaAlertItem(view: OutputView) -> JSONValue {
        typealias Schema = SchemaBuilder
        let string = Schema.string()
        var fields = [
            "id": string, "lines": Schema.array(items: string), "effect": string,
            "header": Schema.string("External text; fenced with --wrap-untrusted."),
            "description": Schema.string("External text; capped at 240 characters in the summary view."),
            "descriptionTruncated": Schema.boolean(defaultFalse: true)
        ]
        if view == .full {
            fields["activePeriods"] = Schema.array(
                items: Schema.object(
                    properties: ["start": string, "end": string], additionalProperties: .bool(false)),
                defaultEmpty: true)
        }
        return Schema.object(
            properties: fields, required: ["id", "lines", "header"], additionalProperties: .bool(false))
    }

    private static func transitItem() -> JSONValue {
        typealias Schema = SchemaBuilder
        let string = Schema.string()
        let integer = Schema.integer()
        let endpoint = Schema.object(
            properties: [
                "coordinate": Schema.object(
                    properties: ["lat": Schema.number(), "lon": Schema.number()],
                    required: ["lat", "lon"], additionalProperties: .bool(false)),
                "name": string, "id": string
            ],
            required: ["coordinate"], additionalProperties: .bool(false))
        let leg = Schema.object(
            properties: [
                "mode": Schema.string(enumValues: ["walk", "subway", "bus", "train", "light_rail", "rail"]),
                "distanceMeters": integer, "durationSeconds": integer, "instruction": string, "line": string,
                "headsign": string, "agency": string, "departureStop": string, "arrivalStop": string,
                "departureTime": string, "arrivalTime": string, "stopCount": integer
            ],
            required: ["mode"], additionalProperties: .bool(false))
        return Schema.object(
            properties: [
                "origin": endpoint, "destination": endpoint, "durationSeconds": integer,
                "distanceMeters": integer, "departureTime": string, "arrivalTime": string,
                "legs": Schema.array(items: leg)
            ],
            required: ["origin", "destination", "durationSeconds", "distanceMeters", "legs"],
            additionalProperties: .bool(false))
    }
}
