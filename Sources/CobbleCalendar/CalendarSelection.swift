import Foundation
import SmithCore

struct CalendarSelection {
    var selected: [CalendarInfo] = []
    var skipped: [CalendarSkippedRef] = []
    var failures: [SmithError] = []

    init(
        inventory: [CalendarInfo], configured: [CobbleCalendarSelectionRule]?, options: CalendarReadOptions,
        window: CalendarReadWindow, calendar: Calendar
    ) throws {
        guard !options.allCalendars || (options.calendars.isEmpty && options.source == nil) else {
            throw usageError("--all-calendars cannot be combined with --calendar or --source.")
        }
        guard options.source == nil || !options.calendars.isEmpty else {
            throw usageError("--source requires --calendar.")
        }

        let rules: [CobbleCalendarSelectionRule]
        if !options.calendars.isEmpty {
            rules = options.calendars.map { CobbleCalendarSelectionRule(title: $0, source: options.source) }
        } else if !options.allCalendars, let configured {
            rules = configured
        } else {
            selected = inventory
            return
        }

        var selectedIDs: Set<String> = []
        for rule in rules {
            if let days = rule.days, !window.matches(days, in: calendar) {
                skipped.append(CalendarSkippedRef(title: rule.title, source: rule.source, reason: "weekday_rule"))
                continue
            }
            do {
                let match = try Self.resolve(rule, in: inventory)
                if selectedIDs.insert(match.id).inserted { selected.append(match) }
            } catch {
                failures.append(error)
            }
        }
    }

    static func resolve(
        _ rule: CobbleCalendarSelectionRule, in inventory: [CalendarInfo]
    ) throws(SmithError) -> CalendarInfo {
        let matches = inventory.filter {
            $0.title.caseInsensitiveCompare(rule.title) == .orderedSame
                && (rule.source == nil || rule.source?.caseInsensitiveCompare($0.source) == .orderedSame)
        }
        guard matches.count == 1, let match = matches.first else {
            throw resolutionFailure(rule, matches: matches)
        }
        return match
    }

    private static func resolutionFailure(_ rule: CobbleCalendarSelectionRule, matches: [CalendarInfo]) -> SmithError {
        let target = rule.source.map { "\(rule.title) (\($0))" } ?? rule.title
        guard !matches.isEmpty else {
            return SmithError(
                code: "calendar_not_found", message: "Calendar \(target) was not found.", exitCode: .notFound
            )
        }
        return SmithError(
            code: "ambiguous_target",
            message: "Multiple Calendars match \(target). Use --source or configure a Calendar Source.",
            exitCode: .ambiguousTarget,
            candidates: matches.map { SmithCandidate(id: $0.id, title: $0.title, source: $0.source) }
        )
    }
}

extension CalendarInfo {
    var coverage: CalendarSummaryRef {
        CalendarSummaryRef(id: id, title: title, source: source)
    }
}

extension CalendarEventRecord {
    var coverage: CalendarSummaryRef {
        CalendarSummaryRef(id: calendarId, title: calendarTitle, source: source)
    }
}
