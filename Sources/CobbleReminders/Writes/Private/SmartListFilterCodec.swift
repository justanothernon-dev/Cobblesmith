import Foundation
import SmithCore

// Native filterData shapes adapted from remctl (MIT License).
// Copyright (c) 2026 RemCTL contributors.
/// UTF-8 JSON and keyed-archive `REMSmartList.filterData` codec and supported-filter validator.
public enum SmartListFilterCodec {
    static var invalid: SmithError {
        RemindersChecks.usage("invalid_smart_list_filter", "Unsupported or conflicting Smart List filter.")
    }

    static func validatePreAccess(_ spec: ReminderSmartListFilterInput) throws {
        guard ["all", "any"].contains(spec.match), spec.includeLists.count <= 1, spec.excludeLists.isEmpty,
            !spec.untagged, spec.relativeRange == nil, spec.flagged != false
        else { throw invalid }
        _ = try RemindersChecks.priority(spec.priority)
        for tag in spec.tags {
            _ = try RemindersChecks.title(tag.trimmingCharacters(in: .init(charactersIn: "#")))
        }
        _ = try dateFilter(spec)
        if let time = spec.timeOfDay {
            let key = time == "no-time" ? "noTime" : time
            guard ["morning", "afternoon", "evening", "night", "noTime"].contains(key) else { throw invalid }
        }
        if let vehicle = spec.vehicle {
            guard spec.location == nil, ["connected", "disconnected"].contains(vehicle) else { throw invalid }
        } else if let location = spec.location {
            try LocationInputGuard.validate(location)
        }
        let hasRule = spec.flagged != nil || spec.priority != nil || !spec.tags.isEmpty
            || !spec.includeLists.isEmpty || spec.datePreset != nil || spec.dateFrom != nil
            || spec.dateTo != nil || spec.timeOfDay != nil || spec.vehicle != nil || spec.location != nil
        guard hasRule else { throw invalid }
    }

    public static func encode(_ spec: ReminderSmartListFilterInput) throws -> Data {
        guard ["all", "any"].contains(spec.match), spec.includeLists.count <= 1, spec.excludeLists.isEmpty,
            !spec.untagged, spec.relativeRange == nil, spec.flagged != false
        else { throw invalid }
        var data: [String: Any] = [:]
        let operation = spec.match == "all" ? "and" : "or"
        data["flagged"] = spec.flagged
        if let priority = try RemindersChecks.priority(spec.priority) { data["priorities"] = [priority] }
        if !spec.tags.isEmpty {
            let names = try spec.tags.map {
                try RemindersChecks.title($0.trimmingCharacters(in: .init(charactersIn: "#")))
            }
            data["hashtags"] = ["hashtags": ["include": names, "exclude": [], "operation": operation]]
        }
        if let list = spec.includeLists.first {
            guard let uuid = RemindersIdentifier.normalizeUUID(list) else { throw invalid }
            data["lists"] = ["include": [uuid], "exclude": []]
        }
        data["date"] = try dateFilter(spec)
        if let time = spec.timeOfDay {
            let key = time == "no-time" ? "noTime" : time
            guard ["morning", "afternoon", "evening", "night", "noTime"].contains(key) else { throw invalid }
            data["time"] = [key: ""]
        }
        data["location"] = try locationFilter(spec)
        guard !data.isEmpty else { throw invalid }
        if data.count > 1 || operation == "or" { data["operation"] = operation }
        return try JSONSerialization.data(withJSONObject: data, options: .sortedKeys)
    }

    private static func dateFilter(_ spec: ReminderSmartListFilterInput) throws -> [String: Any]? {
        if let preset = spec.datePreset {
            guard spec.dateFrom == nil, spec.dateTo == nil, preset == "today" else { throw invalid }
            return ["today": false]
        }
        guard spec.dateFrom != nil || spec.dateTo != nil else { return nil }
        guard let from = spec.dateFrom, let end = spec.dateTo, from <= end else { throw invalid }
        return [
            "dateRange": try [from, end].map { raw in
                let parsed = try RemindersDateParser.parse(raw)
                guard parsed.isAllDay, raw == parsed.formatted else { throw invalid }
                return raw.split(separator: "-").reversed().joined(separator: "-")
            }
        ]
    }

    private static func locationFilter(_ spec: ReminderSmartListFilterInput) throws -> [String: Any]? {
        if let vehicle = spec.vehicle {
            guard spec.location == nil, ["connected", "disconnected"].contains(vehicle) else { throw invalid }
            return ["vehicle": vehicle]
        }
        guard let location = spec.location else { return nil }
        try LocationInputGuard.validate(location)
        guard let lat = location.latitude, let lon = location.longitude, let title = location.title else {
            throw invalid
        }
        return [
            "location": [
                "title": title, "latitude": lat, "longitude": lon,
                "radius": location.radiusMeters ?? 100,
                "proximity": try LocationInputGuard.proximity(location.proximity) == "leaving" ? "leave" : "enter"
            ]
        ]
    }
}
