import CReminderKit
import CobbleReminders
import Foundation
import SmithCore
import Testing

private func verify(_ source: NSObject, _ copy: NSObject) throws {
    try CRKReminderBridge.verifyClonedSchedule(copy, matchesSource: source)
}

private func expectMismatch(_ source: NSObject, _ copy: NSObject, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        try verify(source, copy)
        Issue.record("Expected the cloned schedule to fail verification", sourceLocation: sourceLocation)
    } catch {
        let failure = RemindersRuntimeBridge.translateError(error)
        #expect(failure.code == "verification_mismatch", sourceLocation: sourceLocation)
        #expect(failure.exitCode == .runtimeOrUncertainFailure, sourceLocation: sourceLocation)
    }
}

@Suite("Cloned recurrence rules are verified by value")
struct RemindersClonedRecurrenceTests {
    static let weekly = RuleSpec(frequency: 2, interval: 2, firstDay: 2, weekdays: [[3, 0], [5, 0]])
    static let ordinal = RuleSpec(
        frequency: 3, weekdays: [[6, -1]], monthDays: [1, 15], months: [3, 9], weeks: [10, 20],
        yearDays: [100, 200], positions: [-1, 1], end: .date(ScheduleFixture.moment))
    static let rules: [RuleSpec] = [
        RuleSpec(), weekly, ordinal, RuleSpec(interval: 3), RuleSpec(frequency: 4, end: .count(5))
    ]

    static let drifted: [RuleSpec] = [
        ordinal.with(\.frequency, 2), ordinal.with(\.interval, 2), ordinal.with(\.firstDay, 1),
        ordinal.with(\.weekdays, [[5, -1]]), ordinal.with(\.weekdays, [[6, 2]]), ordinal.with(\.weekdays, []),
        ordinal.with(\.monthDays, [1, 16]), ordinal.with(\.months, [3]), ordinal.with(\.weeks, [10, 21]),
        ordinal.with(\.yearDays, []), ordinal.with(\.positions, [1]),
        ordinal.with(\.end, .date(ScheduleFixture.moment.addingTimeInterval(86_400))),
        ordinal.with(\.end, .count(5)), ordinal.with(\.end, nil)
    ]

    @Test("Identical rules pass whatever their identifiers and ordering")
    func identicalRulesPass() throws {
        var reordered = Self.rules.reversed().map { $0 }
        reordered[2] = Self.ordinal.with(\.monthDays, [15, 1]).with(\.positions, [1, -1])
        reordered[3] = Self.weekly.with(\.weekdays, [[5, 0], [3, 0]])
        try verify(ScheduleFixture.storage(rules: Self.rules), ScheduleFixture.storage(rules: reordered))
        try verify(ScheduleFixture.storage(rules: [RuleSpec]()), ScheduleFixture.storage(rules: [RuleSpec]()))
    }

    @Test("One differing field under the same rule count fails", arguments: drifted)
    func driftedRuleFails(_ drift: RuleSpec) throws {
        try verify(ScheduleFixture.storage(rules: [Self.ordinal]), ScheduleFixture.storage(rules: [Self.ordinal]))
        expectMismatch(
            try ScheduleFixture.storage(rules: [Self.ordinal]), try ScheduleFixture.storage(rules: [drift]))
    }

    @Test("Rules are compared as a multiset, not as a set")
    func repeatedRulesKeepTheirMultiplicity() throws {
        let daily = RuleSpec(), monthly = RuleSpec(frequency: 3)
        expectMismatch(
            try ScheduleFixture.storage(rules: [daily, daily, monthly]),
            try ScheduleFixture.storage(rules: [daily, monthly, monthly]))
    }

    @Test("A matching parent cannot vouch for a Subtask whose rule changed")
    func subtaskRuleIsVerifiedOnItsOwn() throws {
        let parent = try ScheduleFixture.storage(rules: [Self.weekly])
        try verify(parent, ScheduleFixture.storage(rules: [Self.weekly]))
        expectMismatch(
            try ScheduleFixture.storage(rules: [RuleSpec()]), try ScheduleFixture.storage(rules: [Self.weekly]))
    }
}

@Suite("Cloned alarms are verified by value")
struct RemindersClonedAlarmTests {
    static let place = PlaceSpec()
    static let alarms: [AlarmSpec] = [
        AlarmSpec(AlarmSpec.at(hour: 9), acknowledged: ScheduleFixture.moment), AlarmSpec(.offset(-900)),
        AlarmSpec(.place(place)), AlarmSpec(.vehicle(1)),
        AlarmSpec(.contact(phones: ["+14155550123"], emails: ["sam@example.com", "kit@example.com"])),
        AlarmSpec(.earlyReminder(unit: 2, count: -1))
    ]

    static func drifted(_ field: WritableKeyPath<PlaceSpec, Double>, _ value: Double) -> AlarmSpec {
        var changed = place
        changed[keyPath: field] = value
        return AlarmSpec(.place(changed))
    }

    /// Each pair holds a source alarm and a same-count copy that differs in one way.
    static let drifts: [[AlarmSpec]] = [
        [alarms[0], AlarmSpec(.offset(-900), acknowledged: ScheduleFixture.moment)],
        [alarms[0], AlarmSpec(AlarmSpec.at(hour: 9, minute: 5), acknowledged: ScheduleFixture.moment)],
        [alarms[0], AlarmSpec(AlarmSpec.at(hour: 9))],
        [alarms[0], AlarmSpec(AlarmSpec.at(hour: 9), acknowledged: ScheduleFixture.moment.addingTimeInterval(60))],
        [alarms[1], AlarmSpec(.offset(-1800))],
        [alarms[2], drifted(\.latitude, 40.6)], [alarms[2], drifted(\.longitude, -73.5)],
        [alarms[2], drifted(\.radius, 200)],
        [alarms[2], AlarmSpec(.place(PlaceSpec(title: "Ferry Terminal")))],
        [alarms[2], AlarmSpec(.place(PlaceSpec(proximity: 2)))],
        [alarms[3], AlarmSpec(.vehicle(2))],
        [alarms[4], AlarmSpec(.contact(phones: ["+14155550199"], emails: ["sam@example.com", "kit@example.com"]))],
        [alarms[4], AlarmSpec(.contact(phones: ["+14155550123"], emails: ["sam@example.com"]))],
        [alarms[5], AlarmSpec(.earlyReminder(unit: 2, count: -2))],
        [alarms[5], AlarmSpec(.earlyReminder(unit: 1, count: -1))]
    ]

    @Test("Identical alarms pass with fresh identifiers in another order")
    func identicalAlarmsPass() throws {
        var copies = Self.alarms.reversed().map { AlarmSpec($0.trigger, acknowledged: $0.acknowledged) }
        copies[1] = AlarmSpec(.contact(phones: ["+14155550123"], emails: ["kit@example.com", "sam@example.com"]))
        try verify(ScheduleFixture.storage(alarms: Self.alarms), ScheduleFixture.storage(alarms: copies))
    }

    @Test("One differing trigger or acknowledgement under the same alarm count fails", arguments: drifts)
    func driftedAlarmFails(_ pair: [AlarmSpec]) throws {
        let rest = Self.alarms.filter { $0.uid != pair[0].uid }
        try verify(
            ScheduleFixture.storage(alarms: rest + [pair[0]]), ScheduleFixture.storage(alarms: [pair[0]] + rest))
        expectMismatch(
            try ScheduleFixture.storage(alarms: rest + [pair[0]]),
            try ScheduleFixture.storage(alarms: [pair[1]] + rest))
    }

    @Test("Alarms are compared as a multiset, not as a set")
    func repeatedAlarmsKeepTheirMultiplicity() throws {
        let early = AlarmSpec.Trigger.offset(-900), late = AlarmSpec.Trigger.offset(-300)
        expectMismatch(
            try ScheduleFixture.storage(alarms: [AlarmSpec(early), AlarmSpec(early), AlarmSpec(late)]),
            try ScheduleFixture.storage(alarms: [AlarmSpec(early), AlarmSpec(late), AlarmSpec(late)]))
    }

    @Test("A snoozed alarm must still point at the same original trigger")
    func snoozeLinkIsComparedByTheTriggerItNames() throws {
        let original = AlarmSpec(AlarmSpec.at(hour: 9), uid: "source-original")
        let other = AlarmSpec(.offset(-900), uid: "source-other")
        let source = [original, other, AlarmSpec(AlarmSpec.at(hour: 10), snoozeOf: "source-original")]
        func copy(snoozeOf: String?) -> [AlarmSpec] {
            [
                AlarmSpec(AlarmSpec.at(hour: 10), snoozeOf: snoozeOf), AlarmSpec(.offset(-900), uid: "copy-other"),
                AlarmSpec(AlarmSpec.at(hour: 9), uid: "copy-original")
            ]
        }
        // A copy may renumber the link to its own alarm or keep the source alarm's identifier.
        try verify(
            ScheduleFixture.storage(alarms: source), ScheduleFixture.storage(alarms: copy(snoozeOf: "copy-original")))
        try verify(
            ScheduleFixture.storage(alarms: source), ScheduleFixture.storage(alarms: copy(snoozeOf: "source-original")))
        expectMismatch(
            try ScheduleFixture.storage(alarms: source), try ScheduleFixture.storage(alarms: copy(snoozeOf: nil)))
        expectMismatch(
            try ScheduleFixture.storage(alarms: source),
            try ScheduleFixture.storage(alarms: copy(snoozeOf: "copy-other")))
        expectMismatch(
            try ScheduleFixture.storage(alarms: source),
            try ScheduleFixture.storage(alarms: copy(snoozeOf: "nowhere")))
        expectMismatch(
            try ScheduleFixture.storage(alarms: [AlarmSpec(AlarmSpec.at(hour: 10), snoozeOf: "orphan-a")]),
            try ScheduleFixture.storage(alarms: [AlarmSpec(AlarmSpec.at(hour: 10), snoozeOf: "orphan-b")]))
    }

    @Test("A matching parent cannot vouch for a Subtask whose alarm changed")
    func subtaskAlarmIsVerifiedOnItsOwn() throws {
        try verify(ScheduleFixture.storage(alarms: Self.alarms), ScheduleFixture.storage(alarms: Self.alarms))
        expectMismatch(
            try ScheduleFixture.storage(alarms: [AlarmSpec(.offset(-900))]),
            try ScheduleFixture.storage(alarms: [AlarmSpec(.offset(-600))]))
    }
}
