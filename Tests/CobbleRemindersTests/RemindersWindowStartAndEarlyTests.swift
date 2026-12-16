import CobbleReminders
import Foundation
import SmithCore
import Testing

@Suite("Reminders Start-Aware and Early Reminder Window Matching")
struct RemindersWindowStartAndEarlyTests {
    // Proves Early Reminder helper identifies "before" offsets and computes calendar fire dates across all units.
    @Test func earlyReminderHelperComputesFireDatesAndIgnoresNonBeforeDeltas() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let timedDue = try #require(ISO8601DateFormatter().date(from: "2026-12-10T18:00:00Z")) // 10:00 PST
        let allDayDue = try #require(ISO8601DateFormatter().date(from: "2026-12-10T08:00:00Z")) // 00:00 PST

        struct EarlyCase { let unit: Int; let count: Int; let due: Date; let expectedISO: String }
        let cases: [EarlyCase] = [
            .init(unit: 0, count: -15, due: timedDue, expectedISO: "2026-12-10T17:45:00Z"),
            .init(unit: 1, count: -2, due: timedDue, expectedISO: "2026-12-10T16:00:00Z"),
            .init(unit: 2, count: -3, due: timedDue, expectedISO: "2026-12-07T18:00:00Z"),
            .init(unit: 3, count: -1, due: timedDue, expectedISO: "2026-12-03T18:00:00Z"),
            .init(unit: 4, count: -1, due: timedDue, expectedISO: "2026-11-10T18:00:00Z"),
            .init(unit: 0, count: -30, due: allDayDue, expectedISO: "2026-12-10T07:30:00Z"),
            .init(unit: 1, count: -2, due: allDayDue, expectedISO: "2026-12-10T06:00:00Z")
        ]
        for item in cases {
            let alert = try #require(ReminderEarlyAlertRecord.fromDelta(unit: item.unit, count: item.count))
            #expect(alert.isBefore)
            let expected = ISO8601DateFormatter().date(from: item.expectedISO)
            #expect(alert.fireDate(relativeTo: item.due, calendar: calendar) == expected)
        }

        let afterAlert = try #require(ReminderEarlyAlertRecord.fromDelta(unit: 0, count: 15))
        let atDueAlert = try #require(ReminderEarlyAlertRecord.fromDelta(unit: 0, count: 0))
        let unknownAlert = ReminderEarlyAlertRecord(unit: "year", value: 1, label: "1 year before")
        #expect(!afterAlert.isBefore && afterAlert.fireDate(relativeTo: timedDue, calendar: calendar) == nil)
        #expect(!atDueAlert.isBefore && atDueAlert.fireDate(relativeTo: timedDue, calendar: calendar) == nil)
        #expect(unknownAlert.isBefore && unknownAlert.fireDate(relativeTo: timedDue, calendar: calendar) == nil)
    }

    // Proves start-date matching across date windows, UTC vs local midnight, mixed timed due, and overdue exclusion.
    @Test func startDateMatchesAcrossDateWindowsAndHandlesAllDayAndTimedStorage() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let laZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-01T18:00:00Z")) // 10:00 PST

        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY, ZSTARTDATE
        ) VALUES
            (401, 1, 11, '10000000-0000-4000-8000-000000000401', 'UTC midnight all-day start', 0,
             \(ts("2026-12-10T00:00:00Z")), 1, \(ts("2026-12-01T00:00:00Z"))),
            (402, 1, 11, '10000000-0000-4000-8000-000000000402', 'Local midnight all-day start', 0,
             \(ts("2026-12-10T08:00:00Z")), 1, \(ts("2026-12-01T08:00:00Z"))),
            (403, 1, 11, '10000000-0000-4000-8000-000000000403', 'Timed due with local midnight start', 0,
             \(ts("2026-12-10T22:00:00Z")), 0, \(ts("2026-12-01T08:00:00Z"))),
            (404, 1, 11, '10000000-0000-4000-8000-000000000404', 'Start-only undated task', 0,
             NULL, 1, \(ts("2026-11-29T00:00:00Z"))),
            (405, 1, 11, '10000000-0000-4000-8000-000000000405', 'Already overdue despite start', 0,
             \(ts("2026-11-30T00:00:00Z")), 1, \(ts("2026-11-28T00:00:00Z"))),
            (406, 1, 11, '10000000-0000-4000-8000-000000000406', 'Starts tomorrow', 0,
             \(ts("2026-12-12T00:00:00Z")), 1, \(ts("2026-12-02T00:00:00Z"))),
            (407, 1, 11, '10000000-0000-4000-8000-000000000407', 'Starts day 9', 0,
             \(ts("2026-12-15T00:00:00Z")), 1, \(ts("2026-12-09T00:00:00Z")));
        """)

        let service = RemindersWindowTestSupport.service(fixture, timeZone: laZone, now: now)
        let today = try service.list(options: .init(window: .today)).results
        let todayIDs = Set(today.map(\.id))
        #expect(todayIDs.contains("10000000-0000-4000-8000-000000000401"))
        #expect(todayIDs.contains("10000000-0000-4000-8000-000000000402"))
        #expect(todayIDs.contains("10000000-0000-4000-8000-000000000403"))
        #expect(todayIDs.contains("10000000-0000-4000-8000-000000000404"))
        #expect(!todayIDs.contains("10000000-0000-4000-8000-000000000405"))
        #expect(!todayIDs.contains("10000000-0000-4000-8000-000000000406"))
        #expect(today.first { $0.id == "10000000-0000-4000-8000-000000000401" }?.startDate == "2026-12-01")
        #expect(today.first { $0.id == "10000000-0000-4000-8000-000000000403" }?.startDate == "2026-12-01T08:00:00Z")

        let tomorrowIDs = Set(try service.list(options: .init(window: .tomorrow)).results.map(\.id))
        #expect(tomorrowIDs.contains("10000000-0000-4000-8000-000000000406"))
        #expect(tomorrowIDs.contains("10000000-0000-4000-8000-000000000404"))
        #expect(!tomorrowIDs.contains("10000000-0000-4000-8000-000000000405"))

        let weekIDs = Set(try service.list(options: .init(window: .days(7))).results.map(\.id))
        #expect(weekIDs.contains("10000000-0000-4000-8000-000000000406"))
        #expect(!weekIDs.contains("10000000-0000-4000-8000-000000000407"))

        let upcomingIDs = Set(try service.list(options: .init(window: .days(10))).results.map(\.id))
        #expect(upcomingIDs.contains("10000000-0000-4000-8000-000000000407"))

        let dueIDs = Set(try service.list(options: .init(from: "2026-12-09", end: "2026-12-10")).results.map(\.id))
        #expect(dueIDs.contains("10000000-0000-4000-8000-000000000407"))
        #expect(!dueIDs.contains("10000000-0000-4000-8000-000000000405"))
    }

    // Proves "before" Early Reminders surface across all units, persist across days until due, and ignore after/at-due.
    @Test func earlyRemindersMatchAcrossAllUnitsAndPersistThroughDueDate() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (411, 1, 11, '10000000-0000-4000-8000-000000000411', 'All-day 15m early', 0,
             \(ts("2026-12-02T00:00:00Z")), 1,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":0,"dueDateDeltaCount":-15}]}' AS BLOB)),
            (412, 1, 11, '10000000-0000-4000-8000-000000000412', 'All-day 2h early', 0,
             \(ts("2026-12-02T00:00:00Z")), 1,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":1,"dueDateDeltaCount":-2}]}' AS BLOB)),
            (413, 1, 11, '10000000-0000-4000-8000-000000000413', '3 days early multi-day', 0,
             \(ts("2026-12-05T00:00:00Z")), 1,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-3}]}' AS BLOB)),
            (414, 1, 11, '10000000-0000-4000-8000-000000000414', '1 week early', 0,
             \(ts("2026-12-08T10:00:00Z")), 0,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":3,"dueDateDeltaCount":-1}]}' AS BLOB)),
            (415, 1, 11, '10000000-0000-4000-8000-000000000415', '1 month early', 0,
             \(ts("2027-01-01T00:00:00Z")), 1,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":4,"dueDateDeltaCount":-1}]}' AS BLOB)),
            (416, 1, 11, '10000000-0000-4000-8000-000000000416', 'After and at-due ignored', 0,
             \(ts("2026-12-04T00:00:00Z")), 1,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":3},
                   {"dueDateDeltaUnit":0,"dueDateDeltaCount":0}]}' AS BLOB));
        """)

        let dec1 = try RemindersWindowTestSupport.today(fixture, nowISO: "2026-12-01T14:00:00Z").results
        let dec1IDs = Set(dec1.map(\.id))
        #expect(dec1IDs.contains("10000000-0000-4000-8000-000000000411"))
        #expect(dec1IDs.contains("10000000-0000-4000-8000-000000000412"))
        #expect(!dec1IDs.contains("10000000-0000-4000-8000-000000000413"))
        #expect(dec1IDs.contains("10000000-0000-4000-8000-000000000414"))
        #expect(dec1IDs.contains("10000000-0000-4000-8000-000000000415"))
        #expect(!dec1IDs.contains("10000000-0000-4000-8000-000000000416"))

        // Multi-day persistence: 3 days before Dec 5 fires on Dec 2 and stays visible Dec 2..Dec 5, gone on Dec 6.
        for dayISO in ["2026-12-02T12:00:00Z", "2026-12-03T12:00:00Z", "2026-12-04T12:00:00Z", "2026-12-05T12:00:00Z"] {
            let ids = Set(try RemindersWindowTestSupport.today(fixture, nowISO: dayISO).results.map(\.id))
            #expect(ids.contains("10000000-0000-4000-8000-000000000413"))
        }
        let dec6IDs = Set(
            try RemindersWindowTestSupport.today(fixture, nowISO: "2026-12-06T12:00:00Z").results.map(\.id)
        )
        #expect(!dec6IDs.contains("10000000-0000-4000-8000-000000000413"))
    }

    // Proves primary ZREMCDDUEDATEDELTAALERT table hydrates Early Reminders even when ZDUEDATEDELTAALERTSDATA is NULL.
    @Test func earlyRemindersHydrateFromPrimaryDeltaAlertTableWithoutBlobFallback() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        try RemindersWindowTestSupport.seed(fixture, """
        CREATE TABLE ZREMCDDUEDATEDELTAALERT (
            Z_PK INTEGER PRIMARY KEY, ZREMINDERIDENTIFIER VARCHAR,
            ZDUEDATEDELTAUNIT INTEGER, ZDUEDATEDELTACOUNT INTEGER, ZSORTORDER INTEGER
        );
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY, ZDUEDATEDELTAALERTSDATA
        ) VALUES (
            420, 1, 11, '10000000-0000-4000-8000-000000000420', 'Primary table early alert', 0,
            \(ts("2026-12-03T00:00:00Z")), 1, NULL
        );
        INSERT INTO ZREMCDDUEDATEDELTAALERT (
            Z_PK, ZREMINDERIDENTIFIER, ZDUEDATEDELTAUNIT, ZDUEDATEDELTACOUNT, ZSORTORDER
        ) VALUES (1, '10000000-0000-4000-8000-000000000420', 2, -2, 0);
        """)

        let today = try RemindersWindowTestSupport.today(fixture, nowISO: "2026-12-01T14:00:00Z").results
        let match = try #require(today.first { $0.id == "10000000-0000-4000-8000-000000000420" })
        #expect(match.earlyReminders == [ReminderEarlyAlertRecord(unit: "day", value: 2, label: "2 days before")])
    }

    // Proves completed items skip start/early/created-today even with --completed, and overdue/now skip those paths.
    @Test func completedRemindersAndOverdueNowExcludeStartAndEarlyMatches() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY,
            ZSTARTDATE, ZCREATIONDATE, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (431, 1, 11, '10000000-0000-4000-8000-000000000431', 'Completed start match', 1,
             \(ts("2026-12-10T00:00:00Z")), 1, \(ts("2026-12-01T00:00:00Z")), NULL, NULL),
            (432, 1, 11, '10000000-0000-4000-8000-000000000432', 'Completed early match', 1,
             \(ts("2026-12-03T00:00:00Z")), 1, NULL, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-2}]}' AS BLOB)),
            (433, 1, 11, '10000000-0000-4000-8000-000000000433', 'Completed created today', 1,
             NULL, 0, NULL, \(ts("2026-12-01T10:00:00Z")), NULL),
            (434, 1, 11, '10000000-0000-4000-8000-000000000434', 'Completed due today', 1,
             \(ts("2026-12-01T00:00:00Z")), 1, NULL, NULL, NULL),
            (435, 1, 11, '10000000-0000-4000-8000-000000000435', 'Open past start due future', 0,
             \(ts("2026-12-10T00:00:00Z")), 1, \(ts("2026-11-29T00:00:00Z")), NULL, NULL),
            (436, 1, 11, '10000000-0000-4000-8000-000000000436', 'Open early fired yesterday', 0,
             \(ts("2026-12-05T00:00:00Z")), 1, NULL, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-5}]}' AS BLOB));
        """)

        let service = try RemindersWindowTestSupport.service(fixture, nowISO: "2026-12-01T14:20:00Z")
        let todayWithCompleted = Set(
            try service.list(options: .init(state: .all, window: .today, createdToday: true)).results.map(\.id)
        )
        #expect(!todayWithCompleted.contains("10000000-0000-4000-8000-000000000431"))
        #expect(!todayWithCompleted.contains("10000000-0000-4000-8000-000000000432"))
        #expect(!todayWithCompleted.contains("10000000-0000-4000-8000-000000000433"))
        #expect(todayWithCompleted.contains("10000000-0000-4000-8000-000000000434"))

        let overdueIDs = Set(try service.list(options: .init(overdue: true)).results.map(\.id))
        let nowIDs = Set(try service.list(options: .init(window: .now)).results.map(\.id))
        for nonDueID in ["10000000-0000-4000-8000-000000000435", "10000000-0000-4000-8000-000000000436"] {
            #expect(!overdueIDs.contains(nonDueID))
            #expect(!nowIDs.contains(nonDueID))
        }
    }

    private func ts(_ iso: String) -> Double {
        RemindersWindowTestSupport.appleTimestamp(iso)
    }
}

enum RemindersWindowTestSupport {
    /// `list --window today` at a fixed instant.
    static func today(
        _ fixture: RemindersSQLiteFixtureBuilder.FixturePaths, nowISO: String
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try service(fixture, nowISO: nowISO).list(options: .init(window: .today))
    }

    static func appleTimestamp(_ iso: String) -> Double {
        guard let date = ISO8601DateFormatter().date(from: iso) else {
            preconditionFailure("Invalid test ISO date: \(iso)")
        }
        return date.timeIntervalSinceReferenceDate
    }

    static func seed(_ fixture: RemindersSQLiteFixtureBuilder.FixturePaths, _ sql: String) throws {
        try RemindersSQLiteFixtureBuilder.seed(fixture, sql)
    }

    static func service(
        _ fixture: RemindersSQLiteFixtureBuilder.FixturePaths,
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt,
        now: Date
    ) -> RemindersReadService {
        RemindersReadService(
            storesDirectory: fixture.storesDir,
            timeZone: timeZone,
            now: { now },
            permissions: { (.granted, .denied) }
        )
    }

    static func service(
        _ fixture: RemindersSQLiteFixtureBuilder.FixturePaths,
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt,
        nowISO: String
    ) throws -> RemindersReadService {
        let now = try #require(ISO8601DateFormatter().date(from: nowISO))
        return service(fixture, timeZone: timeZone, now: now)
    }
}
