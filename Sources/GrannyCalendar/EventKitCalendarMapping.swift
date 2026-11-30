import CoreGraphics
import EventKit
import Foundation
import GrannyCore

func calendarType(_ calendar: EKCalendar) -> String {
    if calendar.isSubscribed { return "subscription" }
    switch calendar.type {
    case .local: return "local"
    case .calDAV: return "caldav"
    case .exchange: return "exchange"
    case .subscription: return "subscription"
    case .birthday: return "birthday"
    @unknown default: return "unknown"
    }
}

func colorHex(_ color: CGColor?) -> String? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let components = color?.converted(to: colorSpace, intent: .defaultIntent, options: nil)?.components,
          components.count >= 3 else { return nil }
    let rgb = components.prefix(3).map { Int((min(1, max(0, $0)) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
}

func eventRecord(_ event: EKEvent, includeDetails: Bool = true) throws -> CalendarEventRecord {
    guard let id = event.eventIdentifier, let start = event.startDate, let end = event.endDate,
          let calendar = event.calendar, let source = calendar.source else {
        throw GrannyError(
            code: "calendar_read_failed",
            message: "EventKit returned an Event without an identifier, dates, or Calendar Source.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
    let recurring = event.hasRecurrenceRules || event.isDetached
    let normalizedEnd = event.isAllDay ? normalizedAllDayEnd(end, start: start) : end
    return CalendarEventRecord(
        eventIdentifier: id, externalIdentifier: event.calendarItemExternalIdentifier, title: event.title ?? "",
        startDate: start, endDate: normalizedEnd, occurrenceDate: recurring ? event.occurrenceDate : nil,
        isDetached: event.isDetached, allDay: event.isAllDay, calendarId: calendar.calendarIdentifier,
        calendarTitle: calendar.title, source: source.title, location: event.location, notes: event.notes,
        url: event.url?.absoluteString, availability: availability(event.availability), isRecurring: recurring,
        alarms: includeDetails ? (event.alarms ?? []).map { alarm($0, relativeTo: start) } : [],
        recurrence: includeDetails ? event.recurrenceRules?.first.flatMap(recurrence) : nil,
        organizer: event.organizer.map(participant), attendees: (event.attendees ?? []).map(participant)
    )
}

func normalizedAllDayEnd(_ end: Date, start: Date, calendar: Calendar = .current) -> Date {
    if end > start, calendar.startOfDay(for: end) == end {
        return end
    }
    return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) ?? end
}

private func alarm(_ alarm: EKAlarm, relativeTo start: Date) -> CalendarAlarm {
    let absolute = alarm.absoluteDate
    let offset = Int(absolute?.timeIntervalSince(start) ?? alarm.relativeOffset)
    return CalendarAlarm(
        relativeOffsetSeconds: offset,
        label: absolute.map { CalendarReadWindow.timestamp($0) } ?? "\(offset)s",
        absoluteDate: absolute.map { CalendarReadWindow.timestamp($0) }
    )
}

private func availability(_ value: EKEventAvailability) -> CalendarAvailability? {
    switch value {
    case .busy: .busy
    case .free: .free
    case .tentative: .tentative
    case .unavailable: .unavailable
    case .notSupported: nil
    @unknown default: nil
    }
}

private func recurrence(_ rule: EKRecurrenceRule) -> CalendarRecurrence? {
    let frequency: CalendarRecurrenceFrequency
    switch rule.frequency {
    case .daily: frequency = .daily
    case .weekly: frequency = .weekly
    case .monthly: frequency = .monthly
    case .yearly: frequency = .yearly
    @unknown default: return nil
    }
    let end = rule.recurrenceEnd
    let count = end?.occurrenceCount ?? 0
    return CalendarRecurrence(
        frequency: frequency, interval: rule.interval,
        endDate: end?.endDate.map { CalendarReadWindow.timestamp($0) }, occurrenceCount: count == 0 ? nil : count
    )
}

private func participant(_ value: EKParticipant) -> CalendarParticipant {
    let url = value.url
    let email = url.scheme?.lowercased() == "mailto" ? url.resourceSpecifierEmail : nil
    return CalendarParticipant(
        name: value.name, email: email, status: participantStatus(value.participantStatus),
        role: participantRole(value.participantRole), isCurrentUser: value.isCurrentUser
    )
}

private extension URL {
    var resourceSpecifierEmail: String? {
        URLComponents(url: self, resolvingAgainstBaseURL: false)?.path
    }
}

private func participantStatus(_ status: EKParticipantStatus) -> String? {
    switch status {
    case .unknown: nil
    case .pending: "pending"
    case .accepted: "accepted"
    case .declined: "declined"
    case .tentative: "tentative"
    case .delegated: "delegated"
    case .completed: "completed"
    case .inProcess: "in_process"
    @unknown default: nil
    }
}

private func participantRole(_ role: EKParticipantRole) -> String? {
    switch role {
    case .unknown: nil
    case .required: "required"
    case .optional: "optional"
    case .chair: "chair"
    case .nonParticipant: "non_participant"
    @unknown default: nil
    }
}
