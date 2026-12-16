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
        try checkSupported(spec)
        _ = try RemindersChecks.priority(spec.priority)
        _ = try tagNames(spec)
        _ = try dateFilter(spec)
        _ = try timeKey(spec)
        if let vehicle = spec.vehicle {
            guard spec.location == nil, ["connected", "disconnected"].contains(vehicle) else { throw invalid }
        } else if let location = spec.location {
            try LocationInputGuard.validate(location)
        }
        let hasRule = spec.flagged != nil || spec.priority != nil || !spec.tags.isEmpty || !spec.includeLists.isEmpty
            || !spec.excludeLists.isEmpty || spec.datePreset != nil || spec.dateFrom != nil
            || spec.dateTo != nil || spec.timeOfDay != nil || spec.vehicle != nil || spec.location != nil
        guard hasRule else { throw invalid }
    }

    public static func encode(_ spec: ReminderSmartListFilterInput) throws -> Data {
        try checkSupported(spec)
        var data: [String: Any] = [:]
        let operation = spec.match == "all" ? "and" : "or"
        data["flagged"] = spec.flagged
        if let priority = try RemindersChecks.priority(spec.priority) { data["priorities"] = [priority] }
        if !spec.tags.isEmpty {
            let names = try tagNames(spec)
            data["hashtags"] = ["hashtags": ["include": names, "exclude": [], "operation": operation]]
        }
        if !spec.includeLists.isEmpty || !spec.excludeLists.isEmpty {
            let include = try spec.includeLists.map(listUUID)
            let exclude = try spec.excludeLists.map(listUUID)
            guard Set(include).isDisjoint(with: exclude) else { throw invalid }
            data["lists"] = ["include": include, "exclude": exclude]
        }
        data["date"] = try dateFilter(spec)
        if let key = try timeKey(spec) { data["time"] = [key: ""] }
        data["location"] = try locationFilter(spec)
        guard !data.isEmpty else { throw invalid }
        if data.count > 1 || operation == "or" { data["operation"] = operation }
        return try JSONSerialization.data(withJSONObject: data, options: .sortedKeys)
    }

    /// Rejects filter shapes the native Smart List cannot store.
    private static func checkSupported(_ spec: ReminderSmartListFilterInput) throws {
        // A rule either includes lists or excludes them; Apple's filter editor never pairs the two.
        guard ["all", "any"].contains(spec.match), spec.includeLists.isEmpty || spec.excludeLists.isEmpty else {
            throw invalid
        }
    }

    private static func listUUID(_ raw: String) throws -> String {
        guard let uuid = RemindersIdentifier.normalizeUUID(raw) else { throw invalid }
        return uuid
    }

    private static func tagNames(_ spec: ReminderSmartListFilterInput) throws -> [String] {
        try spec.tags.map { try RemindersChecks.title($0.trimmingCharacters(in: .init(charactersIn: "#"))) }
    }

    private static func timeKey(_ spec: ReminderSmartListFilterInput) throws -> String? {
        guard let time = spec.timeOfDay else { return nil }
        let key = time == "no-time" ? "noTime" : time
        guard ["morning", "afternoon", "evening", "night", "noTime"].contains(key) else { throw invalid }
        return key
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
