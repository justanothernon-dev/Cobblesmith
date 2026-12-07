import CobbleMaps
import SmithCore

extension SchemaCatalog {
    static var mapsTargets: [SchemaTargetDescriptor] {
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
