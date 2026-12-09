import CReminderKit
import Foundation
import SQLite3
import Testing
@testable import CobbleReminders

struct RemindersRecurrenceRoundTripTests {
    @Test(arguments: ["-1FR", "-1:fri", "last-fri"])
    func lastFridaySpellingsRoundTripAsRFCWeekday(_ input: String) throws {
        let parsed = try RecurrenceBuilder.parse("monthly \(input)", count: 4, timeZone: .gmt)
        #expect(parsed.daysOfWeek == ["-1FR"])

        let oldJSON = Data("""
            {"frequency":"monthly","interval":1,"daysOfWeek":["\(input)"],"count":4}
            """.utf8)
        let restored = try JSONDecoder().decode(ReminderRecurrenceRecord.self, from: oldJSON)
        let rule = try mutationRule(restored)
        #expect(weekdays(rule)?.first?["dayOfWeek"] == 6)
        #expect(weekdays(rule)?.first?["weekNumber"] == -1)
        #expect(CRKReminder.recurrence(rule) == parsed)
        #expect(try encodedWeekdays(restored) == ["-1FR"])
    }

    @Test func secondMondaySurvivesPreWriteValidationAndReadback() throws {
        let spec = ReminderScheduleInput(due: "2028-02-14", recurrence: "monthly 2nd-mon")
        let schedule = try RemindersChecks.schedule(spec, now: .distantPast, timeZone: .gmt)
        let record = try #require(schedule.recurrence)
        let rule = try mutationRule(record)
        #expect(schedule.due?.weekday == "Monday")
        #expect(weekdays(rule)?.first?["dayOfWeek"] == 2)
        #expect(weekdays(rule)?.first?["weekNumber"] == 2)
        #expect(try encodedWeekdays(#require(CRKReminder.recurrence(rule))) == ["2MO"])
    }

    @Test(arguments: [false, true])
    func lastWorkdayKeepsSetPositionSeparateFromTheWeekdays(februaryOnly: Bool) throws {
        // RFC 5545's last workday example and a yearly variant limited to February.
        let record = ReminderRecurrenceRecord(
            frequency: februaryOnly ? "yearly" : "monthly", daysOfWeek: ["MO", "TU", "WE", "TH", "FR"],
            monthsOfYear: februaryOnly ? [2] : [], setPositions: [-1]
        )
        let rule = try mutationRule(record)
        #expect(weekdays(rule)?.compactMap { $0["dayOfWeek"] } == [2, 3, 4, 5, 6])
        #expect(weekdays(rule)?.compactMap { $0["weekNumber"] } == [0, 0, 0, 0, 0])
        #expect((rule["setPositions"] as? [Int]) == [-1])
        #expect((rule["monthsOfTheYear"] as? [Int]) == record.monthsOfYear)
        #expect(CRKReminder.recurrence(rule) == record)
    }

    @Test func leapDayKeepsMonthAndMonthDay() throws {
        let record = ReminderRecurrenceRecord(frequency: "yearly", daysOfMonth: [29], monthsOfYear: [2])
        let rule = try mutationRule(record)
        #expect((rule["daysOfTheMonth"] as? [Int]) == [29])
        #expect((rule["monthsOfTheYear"] as? [Int]) == [2])
        #expect(CRKReminder.recurrence(rule) == record)
    }

    @Test func sqliteAndBridgeAgreeOnOrdinalWeekdays() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let url = fixture.storesDir.appendingPathComponent("Data-account1.sqlite")
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        try #require(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        RemindersSQLiteFixtureBuilder.exec(try #require(connection), """
            INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER, ZFREQUENCY, ZINTERVAL, ZDAYSOFTHEWEEK)
            VALUES (901, \(RemindersSQLiteFixtureBuilder.entRecurrence), 101, 2, 1,
                    '[{"dayOfTheWeek":6,"weekNumber":-1}]');
            INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER, ZFREQUENCY, ZINTERVAL, ZDAYSOFTHEWEEK, ZSETPOSITIONS)
            VALUES (902, \(RemindersSQLiteFixtureBuilder.entRecurrence), 102, 2, 1,
                    '[{"dayOfTheWeek":2,"weekNumber":0},{"dayOfTheWeek":3,"weekNumber":0},
                      {"dayOfTheWeek":4,"weekNumber":0},{"dayOfTheWeek":5,"weekNumber":0},
                      {"dayOfTheWeek":6,"weekNumber":0}]', '[-1]');
            """)
        let reader = RemindersSQLiteReader(url: url, dates: RemindersReadDates(timeZone: .gmt))
        let snapshot = try reader.read(.reminders, window: nil)
        let byTitle = Dictionary(uniqueKeysWithValues: snapshot.reminders.compactMap { item in
            item.recurrence.map { (item.title, $0) }
        })
        let ordinalSQLite = try #require(byTitle.values.first { $0.daysOfWeek == ["-1FR"] })
        let ordinalRule = try mutationRule(ordinalSQLite)
        #expect(try encodedWeekdays(ordinalSQLite) == ["-1FR"])
        #expect(CRKReminder.recurrence(ordinalRule) == ordinalSQLite)

        let workdaySQLite = try #require(byTitle.values.first { $0.setPositions == [-1] })
        let workdayRule = try mutationRule(workdaySQLite)
        #expect(workdaySQLite.daysOfWeek == ["MO", "TU", "WE", "TH", "FR"])
        #expect(CRKReminder.recurrence(workdayRule) == workdaySQLite)
    }

    private func mutationRule(_ record: ReminderRecurrenceRecord) throws -> [String: Any] {
        var spec = ReminderMutationSpec(listId: FakeRemindersStore.studio)
        spec.recurrence = record
        return try #require(spec.crk.recurrenceRuleToSet)
    }

    private func weekdays(_ rule: [String: Any]) -> [[String: Int]]? {
        rule["daysOfTheWeek"] as? [[String: Int]]
    }

    private func encodedWeekdays(_ record: ReminderRecurrenceRecord) throws -> [String]? {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record))
        return (json as? [String: Any])?["daysOfWeek"] as? [String]
    }
}
