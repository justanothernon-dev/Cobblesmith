import Foundation
import GrannyCore

extension CalendarService {
    /// EventKit stores an exclusive end for all-day Events. A CLI end date includes that entire local day.
    func writeDates(
        start: String?, end: String?, allDay: Bool, existing: CalendarEventRecord? = nil
    ) throws -> DateInterval {
        func parse(_ text: String) throws -> Date {
            let parsed = try CalendarReadWindow.parse(text, in: calendar)
            guard parsed.isLocalDay == allDay else {
                throw usageError("Use YYYY-MM-DD for all-day Events and timestamps with a time zone for timed Events.")
            }
            return parsed.date
        }

        guard var lower = try start.map(parse) ?? existing?.startDate,
              var upper = try end.map(parse) ?? existing?.endDate else {
            throw usageError("Supply both --start and --end.")
        }
        if allDay {
            lower = calendar.startOfDay(for: lower)
            if end != nil {
                upper = try nextLocalDay(after: upper)
            } else if existing?.allDay == false {
                upper = try nextLocalDay(after: upper.addingTimeInterval(-0.001))
            }
        }
        guard lower < upper else { throw usageError("The Event must end after it starts (inclusive all-day dates).") }
        return DateInterval(start: lower, end: upper)
    }

    private func nextLocalDay(after date: Date) throws -> Date {
        guard let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) else {
            throw usageError("The Event date is outside the supported range.")
        }
        return calendar.startOfDay(for: day)
    }

    func recurrence(for request: CalendarCreateRequest, start: Date) throws -> CalendarRecurrence? {
        guard let frequency = request.repeatFrequency else {
            guard request.repeatUntil == nil, request.repeatCount == nil else {
                throw usageError("--repeat-until and --repeat-count require --repeat.")
            }
            return nil
        }
        if let count = request.repeatCount {
            guard count > 0, request.repeatUntil == nil else {
                throw usageError("Use a positive --repeat-count or a --repeat-until date.")
            }
            return CalendarRecurrence(frequency: frequency, occurrenceCount: count)
        }
        let until = try request.repeatUntil.map { text in
            let bound = try CalendarReadWindow.parse(text, in: calendar)
            guard bound.isLocalDay, bound.date >= calendar.startOfDay(for: start) else {
                throw usageError("--repeat-until must be a local date on or after the start date.")
            }
            return CalendarReadWindow.timestamp(try nextLocalDay(after: bound.date).addingTimeInterval(-1))
        }
        return CalendarRecurrence(frequency: frequency, endDate: until)
    }
}

extension CalendarAlarm {
    init(duration: String) throws {
        let pattern = #/-?([0-9]+[smhd])/#
        guard let magnitude = duration.wholeMatch(of: pattern)?.1 else {
            throw usageError("Use a relative --alarm duration such as 15m, 1h, or 1d.")
        }
        let seconds: Int
        if magnitude.dropLast().allSatisfy({ $0 == "0" }) {
            seconds = 0
        } else if let parsed = GrannyDurationParser.idleTimeoutSeconds(String(magnitude))?.seconds {
            seconds = parsed
        } else {
            throw usageError("Alarm duration is too large.")
        }
        self.init(relativeOffsetSeconds: -seconds, label: "\(-seconds)s")
    }
}

func validateCalendarFields(
    title: String?, url: String?, availability: CalendarAvailability?, attendees: [String]
) throws {
    guard attendees.isEmpty else {
        throw GrannyError(
            code: "unsupported_public_eventkit", message: "Public EventKit cannot write attendees.",
            exitCode: .usageError, remediation: "Use Google Calendar for events with attendees or invitations."
        )
    }
    if let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw usageError("Enter a non-blank Event title.")
    }
    if let url, !url.isEmpty, URL(string: url, encodingInvalidCharacters: false)?.scheme == nil {
        throw usageError("Enter an absolute URL for --url.")
    }
    if availability == .unavailable { throw usageError("Use busy, free, or tentative for --availability.") }
}

func readOnlyCalendar(_ title: String) -> GrannyError {
    GrannyError(
        code: "calendar_read_only", message: "Calendar \(title) is read-only.", exitCode: .permissionOrGuardBlocked
    )
}

func crossSourceMove() -> GrannyError {
    GrannyError(
        code: "cross_source_move_unsupported",
        message: "Recreating an Event in another Calendar Source changes its ID and cannot preserve attendees.",
        exitCode: .usageError
    )
}

func unverifiedCalendarWrite(_ action: String) -> GrannyError {
    GrannyError(
        code: "calendar_write_unverified", message: "Could not verify the persisted Calendar \(action).",
        exitCode: .runtimeOrUncertainFailure, remediation: "Inspect the Calendar before retrying.", retrySafe: false
    )
}
