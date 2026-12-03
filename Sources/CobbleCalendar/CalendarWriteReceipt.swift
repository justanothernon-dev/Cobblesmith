import Foundation

extension CalendarService {
    func writeReceipt(
        _ action: String, record: CalendarEventRecord, before: CalendarEventRecord? = nil,
        span: CalendarSpan? = nil, dryRun: Bool = false
    ) -> CalendarWriteOutput {
        let end = inclusiveEnd(of: record)
        var local = calendar
        local.locale = Locale(identifier: "en_US_POSIX")
        let weekdays = local.weekdaySymbols
        let receipt = CalendarWriteReceipt(
            action: action, dryRun: dryRun, deleted: action == "delete" ? !dryRun : nil, span: span?.rawValue,
            calendar: record.calendarTitle, calendarId: record.calendarId, source: record.source,
            start: CalendarReadWindow.timestamp(record.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(end, in: timeZone),
            startWeekday: weekdays[calendar.component(.weekday, from: record.startDate) - 1],
            endWeekday: weekdays[calendar.component(.weekday, from: end) - 1],
            event: !dryRun && action != "delete" ? detail(record, attendees: record.attendees) : nil,
            changes: action == "delete" ? [] : changes(from: before, to: record),
            existingAttendees: before?.attendees ?? []
        )
        return CalendarWriteOutput(
            meta: CalendarMeta(
                command: "calendar \(action)", calendarsAccess: "granted", complete: true, dryRun: dryRun
            ),
            results: [receipt]
        )
    }

    private func inclusiveEnd(of record: CalendarEventRecord) -> Date {
        record.allDay ? calendar.startOfDay(for: record.endDate.addingTimeInterval(-1)) : record.endDate
    }

    private func normalizedRepeatUntilDay(_ isoString: String) -> String {
        guard let date = try? Date.ISO8601FormatStyle().parse(isoString) else { return isoString }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return isoString }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    func changes(from previous: CalendarEventRecord?, to record: CalendarEventRecord) -> [CalendarFieldChange] {
        func fields(_ item: CalendarEventRecord) -> [String: String?] {
            [
                "title": item.title, "allDay": String(item.allDay),
                "start": CalendarReadWindow.timestamp(item.startDate, in: timeZone),
                "end": CalendarReadWindow.timestamp(inclusiveEnd(of: item), in: timeZone),
                "calendar": item.calendarTitle, "source": item.source,
                "location": item.location, "notes": item.notes, "url": item.url,
                "availability": item.availability?.rawValue,
                "alarms": item.alarms.isEmpty ? nil : item.alarms.map {
                    $0.absoluteDate ?? "\($0.relativeOffsetSeconds)s"
                }.sorted().joined(separator: ", "),
                "repeat": item.recurrence?.frequency.rawValue,
                "repeatUntil": item.recurrence?.endDate.map(normalizedRepeatUntilDay),
                "repeatCount": item.recurrence?.occurrenceCount.map(String.init)
            ]
        }
        let before = previous.map(fields) ?? [:]
        let after = fields(record)
        return after.keys.sorted().compactMap { key in
            let old = before[key] ?? nil
            let new = after[key] ?? nil
            return old == new ? nil : CalendarFieldChange(field: key, before: old, after: new)
        }
    }
}
