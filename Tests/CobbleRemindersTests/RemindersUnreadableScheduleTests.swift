import CReminderKit
import CobbleReminders
import Foundation
import Testing

@Suite("Unrecognized or unreadable schedule values fail verification closed")
struct RemindersUnreadableScheduleTests {
    private func expectClosed(
        _ source: NSObject, _ copy: NSObject, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for (left, right) in [(source, copy), (copy, source)] {
            do {
                try CRKReminderBridge.verifyClonedSchedule(right, matchesSource: left)
                Issue.record("Expected verification to fail closed", sourceLocation: sourceLocation)
            } catch {
                #expect(
                    RemindersRuntimeBridge.translateError(error).code == "verification_mismatch",
                    sourceLocation: sourceLocation)
            }
        }
    }

    @Test("An unrecognized recurrence class fails even when both sides hold the same object")
    func unrecognizedRecurrenceClasses() throws {
        let unknown = UnknownRuleFixture()
        expectClosed(ScheduleFixture.storage(rules: [unknown]), ScheduleFixture.storage(rules: [unknown]))
        let known = try RuleSpec().build()
        expectClosed(ScheduleFixture.storage(rules: [known]), ScheduleFixture.storage(rules: [unknown]))
        for (key, value) in [("recurrenceEnd", NSObject()), ("daysOfTheWeek", [NSObject()] as NSArray)] {
            let rule = try RuleSpec().build()
            rule.setValue(value, forKey: key)
            expectClosed(ScheduleFixture.storage(rules: [rule]), ScheduleFixture.storage(rules: [rule]))
        }
    }

    @Test("An unrecognized alarm or trigger class fails even when both sides hold the same object")
    func unrecognizedAlarmClasses() throws {
        let alarm = try AlarmSpec(AlarmSpec.at(hour: 9)).build()
        alarm.setValue(UnknownTriggerFixture(), forKey: "trigger")
        expectClosed(ScheduleFixture.storage(alarms: [alarm]), ScheduleFixture.storage(alarms: [alarm]))
        let stranger = NSObject()
        expectClosed(ScheduleFixture.storage(alarms: [stranger]), ScheduleFixture.storage(alarms: [stranger]))
        let place = try AlarmSpec(.place(PlaceSpec())).build()
        // The setter copies its value, so the stranger has to be copyable.
        place.setValue(NSDateComponents(), forKeyPath: "trigger.structuredLocation")
        expectClosed(ScheduleFixture.storage(alarms: [place]), ScheduleFixture.storage(alarms: [place]))
    }

    @Test("A missing value the schedule depends on fails instead of comparing as equal")
    func missingValues() throws {
        for key in ["trigger", "trigger.dateComponents"] {
            let alarm = try AlarmSpec(AlarmSpec.at(hour: 9)).build()
            alarm.setValue(nil, forKeyPath: key)
            expectClosed(ScheduleFixture.storage(alarms: [alarm]), ScheduleFixture.storage(alarms: [alarm]))
        }
        let rule = try RuleSpec().build()
        rule.setValue(["first"], forKey: "daysOfTheMonth")
        expectClosed(ScheduleFixture.storage(rules: [rule]), ScheduleFixture.storage(rules: [rule]))
    }

    @Test("A storage that cannot be read fails without crashing")
    func unreadableStorage() throws {
        let readable = try ScheduleFixture.storage(alarms: [AlarmSpec(.offset(-900))])
        expectClosed(readable, NSObject())
        expectClosed(readable, RaisingStorageFixture())
        expectClosed(RaisingStorageFixture(), RaisingStorageFixture())
        let mistyped = ScheduleStorageFixture()
        mistyped.setValue("not a collection", forKey: "alarms")
        expectClosed(mistyped, mistyped)
    }
}
