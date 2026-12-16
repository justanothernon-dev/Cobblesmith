import CobbleReminders
import Foundation
import SmithCore
import Testing

@Suite("Reminders Window Sorting, DST, Subtasks, and Created Today")
struct RemindersWindowCreatedTodayTests {
    // Proves effective trigger-date ordering across dueDate, startDate, Early Reminder fireDate, and creationDate.
    @Test func windowResultsSortByEffectiveTriggerDateAcrossMatchSources() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        try RemindersWindowTestSupport.seed(fixture, """
        DELETE FROM ZREMCDREMINDER WHERE ZLIST = 11;
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY,
            ZSTARTDATE, ZCREATIONDATE, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (501, 1, 11, '20000000-0000-4000-8000-000000000501', 'Matched by early fire (08:00)', 0,
             \(ts("2026-12-03T08:00:00Z")), 0, NULL, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-1},
                   {"dueDateDeltaUnit":2,"dueDateDeltaCount":-2}]}' AS BLOB)),
            (502, 1, 11, '20000000-0000-4000-8000-000000000502', 'Matched by start (10:00)', 0,
             \(ts("2026-12-08T10:00:00Z")), 0, \(ts("2026-12-01T10:00:00Z")), NULL, NULL),
            (503, 1, 11, '20000000-0000-4000-8000-000000000503', 'Created today (11:00)', 0,
             NULL, 0, NULL, \(ts("2026-12-01T11:00:00Z")), NULL),
            (504, 1, 11, '20000000-0000-4000-8000-000000000504', 'Due today beats earlier start (13:00)', 0,
             \(ts("2026-12-01T13:00:00Z")), 0, \(ts("2026-11-28T09:00:00Z")), NULL, NULL);
        """)

        let service = try RemindersWindowTestSupport.service(fixture, nowISO: "2026-12-01T14:00:00Z")
        let results = try service.today(options: .init(includeCreatedToday: true)).results
        #expect(results.map(\.id) == [
            "20000000-0000-4000-8000-000000000501", // fireDate = Dec 1 08:00 (earliest of -2d and -1d)
            "20000000-0000-4000-8000-000000000502", // startDate = Dec 1 10:00
            "20000000-0000-4000-8000-000000000503", // creationDate = Dec 1 11:00
            "20000000-0000-4000-8000-000000000504"  // dueDate = Dec 1 13:00 (in-window due beats Nov 28 start)
        ])
    }

    // Proves day/week/month Early Reminders and --created-today honor local calendar DST transitions.
    @Test func calendarDSTBoundariesHoldForEarlyRemindersAndCreatedToday() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let nyZone = try #require(TimeZone(identifier: "America/New_York"))

        try RemindersWindowTestSupport.seed(fixture, """
        DELETE FROM ZREMCDREMINDER WHERE ZLIST = 11;
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY,
            ZCREATIONDATE, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (511, 1, 11, '20000000-0000-4000-8000-000000000511', 'Spring 1d early', 0,
             \(ts("2026-03-09T00:00:00Z")), 1, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-1}]}' AS BLOB)),
            (512, 1, 11, '20000000-0000-4000-8000-000000000512', 'Spring 1w early', 0,
             \(ts("2026-03-15T00:00:00Z")), 1, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":3,"dueDateDeltaCount":-1}]}' AS BLOB)),
            (513, 1, 11, '20000000-0000-4000-8000-000000000513', 'Spring 1mo early', 0,
             \(ts("2026-04-08T00:00:00Z")), 1, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":4,"dueDateDeltaCount":-1}]}' AS BLOB)),
            (514, 1, 11, '20000000-0000-4000-8000-000000000514', 'Created at 23:30 EDT on spring DST', 0,
             NULL, 0, \(ts("2026-03-09T03:30:00Z")), NULL),
            (515, 1, 11, '20000000-0000-4000-8000-000000000515', 'Created at 00:30 EDT next day', 0,
             NULL, 0, \(ts("2026-03-09T04:30:00Z")), NULL),
            (516, 1, 11, '20000000-0000-4000-8000-000000000516', 'Fall-back 1d early', 0,
             \(ts("2026-11-02T00:00:00Z")), 1, NULL,
             CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-1}]}' AS BLOB));
        """)

        // March 7 (day before spring-forward): none of the March 8 fireDates may leak early.
        let mar7 = Set(try RemindersWindowTestSupport.service(
            fixture, timeZone: nyZone, nowISO: "2026-03-07T18:00:00Z"
        ).today(options: .init(includeCreatedToday: true)).results.map(\.id))
        #expect(!mar7.contains("20000000-0000-4000-8000-000000000511"))
        #expect(!mar7.contains("20000000-0000-4000-8000-000000000512"))
        #expect(!mar7.contains("20000000-0000-4000-8000-000000000513"))

        // March 8 (23-hour spring-forward day: 05:00Z .. 04:00Z next day).
        let mar8 = Set(try RemindersWindowTestSupport.service(
            fixture, timeZone: nyZone, nowISO: "2026-03-08T18:00:00Z"
        ).today(options: .init(includeCreatedToday: true)).results.map(\.id))
        #expect(mar8.contains("20000000-0000-4000-8000-000000000511"))
        #expect(mar8.contains("20000000-0000-4000-8000-000000000512"))
        #expect(mar8.contains("20000000-0000-4000-8000-000000000513"))
        #expect(mar8.contains("20000000-0000-4000-8000-000000000514"))
        #expect(!mar8.contains("20000000-0000-4000-8000-000000000515"))

        // October 31 vs November 1 (25-hour fall-back day).
        let oct31 = Set(try RemindersWindowTestSupport.service(
            fixture, timeZone: nyZone, nowISO: "2026-10-31T18:00:00Z"
        ).today().results.map(\.id))
        let nov1 = Set(try RemindersWindowTestSupport.service(
            fixture, timeZone: nyZone, nowISO: "2026-11-01T18:00:00Z"
        ).today().results.map(\.id))
        #expect(!oct31.contains("20000000-0000-4000-8000-000000000516"))
        #expect(nov1.contains("20000000-0000-4000-8000-000000000516"))
    }

    // Proves open Subtasks attach to widened parents and surface standalone when parent is outside the window.
    @Test func openSubtasksAttachToWidenedParentsAndSurfaceStandaloneWhenMatched() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        let twoDaysEarly = #"CAST('{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":2,"dueDateDeltaCount":-2}]}' AS BLOB)"#
        try RemindersWindowTestSupport.seed(fixture, """
        DELETE FROM ZREMCDREMINDER WHERE ZLIST = 11;
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY,
            ZSTARTDATE, ZCREATIONDATE, ZPARENTREMINDER, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (521, 1, 11, '20000000-0000-4000-8000-000000000521', 'Start parent', 0,
             \(ts("2026-12-10T00:00:00Z")), 1, \(ts("2026-12-01T00:00:00Z")), NULL, NULL, NULL),
            (522, 1, 11, '20000000-0000-4000-8000-000000000522', 'Child of start parent', 0,
             NULL, 0, NULL, NULL, 521, NULL),
            (523, 1, 11, '20000000-0000-4000-8000-000000000523', 'Early parent', 0,
             \(ts("2026-12-03T00:00:00Z")), 1, NULL, NULL, NULL, \(twoDaysEarly)),
            (524, 1, 11, '20000000-0000-4000-8000-000000000524', 'Child of early parent', 0,
             NULL, 0, NULL, NULL, 523, NULL),
            (525, 1, 11, '20000000-0000-4000-8000-000000000525', 'Created-today parent', 0,
             NULL, 0, NULL, \(ts("2026-12-01T09:00:00Z")), NULL, NULL),
            (526, 1, 11, '20000000-0000-4000-8000-000000000526', 'Child of created-today parent', 0,
             NULL, 0, NULL, NULL, 525, NULL),
            (527, 1, 11, '20000000-0000-4000-8000-000000000527', 'Out-of-window parent', 0,
             \(ts("2027-02-01T00:00:00Z")), 1, NULL, NULL, NULL, NULL),
            (528, 1, 11, '20000000-0000-4000-8000-000000000528', 'Standalone start child', 0,
             \(ts("2026-12-10T00:00:00Z")), 1, \(ts("2026-12-01T00:00:00Z")), NULL, 527, NULL),
            (529, 1, 11, '20000000-0000-4000-8000-000000000529', 'Standalone early child', 0,
             \(ts("2026-12-03T00:00:00Z")), 1, NULL, NULL, 527, \(twoDaysEarly)),
            (530, 1, 11, '20000000-0000-4000-8000-000000000530', 'Standalone created-today child', 0,
             NULL, 0, NULL, \(ts("2026-12-01T10:00:00Z")), 527, NULL);
        """)

        let service = try RemindersWindowTestSupport.service(fixture, nowISO: "2026-12-01T14:00:00Z")
        let summary = try service.today(options: .init(includeCreatedToday: true, view: .summary)).results
        let full = try service.today(options: .init(includeCreatedToday: true, view: .full)).results
        for (parentID, childTitle) in [
            ("20000000-0000-4000-8000-000000000521", "Child of start parent"),
            ("20000000-0000-4000-8000-000000000523", "Child of early parent"),
            ("20000000-0000-4000-8000-000000000525", "Child of created-today parent")
        ] {
            #expect(summary.first { $0.id == parentID }?.openSubtaskCount == 1)
            #expect(full.first { $0.id == parentID }?.subtasks?.map(\.title) == [childTitle])
        }
        for id in [
            "20000000-0000-4000-8000-000000000528",
            "20000000-0000-4000-8000-000000000529",
            "20000000-0000-4000-8000-000000000530"
        ] {
            let child = try #require(summary.first { $0.id == id })
            #expect(child.parentId == "20000000-0000-4000-8000-000000000527")
            #expect(child.parentTitle == "Out-of-window parent")
        }
    }

    // Proves --created-today surfaces open undated items on today only and gates creationDate in summary view.
    @Test func createdTodayIncludesOpenUndatedItemsAndScopesSummaryCreationDate() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY, ZCREATIONDATE
        ) VALUES
            (541, 1, 11, '20000000-0000-4000-8000-000000000541', 'Undated created today', 0,
             NULL, 0, \(ts("2026-12-01T10:15:00Z"))),
            (542, 1, 11, '20000000-0000-4000-8000-000000000542', 'Undated created yesterday', 0,
             NULL, 0, \(ts("2026-11-30T23:00:00Z"))),
            (543, 1, 11, '20000000-0000-4000-8000-000000000543', 'Future due created today', 0,
             \(ts("2026-12-09T00:00:00Z")), 1, \(ts("2026-12-01T11:00:00Z")));
        UPDATE ZREMCDREMINDER SET ZCREATIONDATE = \(ts("2026-11-20T09:00:00Z"))
        WHERE Z_PK IN (102, 107);
        """)

        let service = try RemindersWindowTestSupport.service(fixture, nowISO: "2026-12-01T14:20:00Z")
        let defaultToday = try service.today().results
        #expect(!defaultToday.contains { $0.id == "20000000-0000-4000-8000-000000000541" })
        #expect(defaultToday.allSatisfy { $0.creationDate == nil })

        let withCreatedToday = try service.today(options: .init(includeCreatedToday: true)).results
        let createdItem = try #require(withCreatedToday.first { $0.id == "20000000-0000-4000-8000-000000000541" })
        #expect(createdItem.creationDate == "2026-12-01T10:15:00Z")
        #expect(!withCreatedToday.contains { $0.id == "20000000-0000-4000-8000-000000000542" })
        #expect(!withCreatedToday.contains { $0.id == "20000000-0000-4000-8000-000000000543" })

        // Passing includeCreatedToday via Swift API to other windows must not leak items or creationDate.
        let leakyOptions = RemindersReadOptions(includeCreatedToday: true, view: .summary)
        let otherWindowResults = [
            try service.tomorrow(options: leakyOptions).results,
            try service.week(options: leakyOptions).results,
            try service.upcoming(days: 5, options: leakyOptions).results,
            try service.due(from: "2026-12-01", to: "2026-12-02", options: leakyOptions).results,
            try service.overdue(options: leakyOptions).results,
            try service.nowWindow(options: leakyOptions).results
        ]
        for results in otherWindowResults {
            #expect(!results.contains { $0.id == "20000000-0000-4000-8000-000000000541" })
            #expect(results.allSatisfy { $0.creationDate == nil })
        }
        #expect(try service.list(options: leakyOptions).results.allSatisfy { $0.creationDate == nil })
        #expect(
            try service.search(query: "Undated", options: leakyOptions).results.allSatisfy { $0.creationDate == nil }
        )

        // Full view always emits creationDate when present.
        let fullGet = try #require(try service.get(id: "20000000-0000-4000-8000-000000000541").results.first)
        #expect(fullGet.creationDate == "2026-12-01T10:15:00Z")
        let fullToday = try service.today(options: .init(view: .full)).results
        let standup = fullToday.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000002" }
        #expect(standup?.creationDate == "2026-11-20T09:00:00Z")
    }

    private func ts(_ iso: String) -> Double {
        RemindersWindowTestSupport.appleTimestamp(iso)
    }
}
