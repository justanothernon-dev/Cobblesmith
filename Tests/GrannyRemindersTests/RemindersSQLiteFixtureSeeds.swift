import Foundation
import SQLite3

extension RemindersSQLiteFixtureBuilder {
    private static func appleTimestamp(_ iso: String) -> Double {
        guard let date = ISO8601DateFormatter().date(from: iso) else {
            preconditionFailure("Invalid fixture ISO date: \(iso)")
        }
        return date.timeIntervalSinceReferenceDate
    }

    static func seedEntitiesAndLists(_ handle: OpaquePointer) {
        let entities: [(Int64, String)] = [
            (entList, "REMCDList"), (entSmartList, "REMCDSmartList"), (entAccount, "REMCDAccount"),
            (entAlarm, "REMCDAlarm"), (entAssignment, "REMCDAssignment"), (entHashtag, "REMCDHashtag"),
            (entRecurrence, "REMCDRecurrenceRule"), (entSharee, "REMCDSharee"),
            (entURLAttachment, "REMCDURLAttachment"), (entImageAttachment, "REMCDImageAttachment")
        ]
        for (ent, name) in entities {
            bindExec(
                handle,
                "INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME, Z_SUPER, Z_MAX) VALUES (\(ent), '\(name)', 0, 100);",
                blobs: []
            )
        }
        bindExec(handle, """
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZMARKEDFORDELETION, ZNAME, ZCKIDENTIFIER)
        VALUES (1, \(entAccount), 0, 'iCloud', '00000000-0000-4000-8000-000000000001');
        INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZISGROUP)
        VALUES (10, \(entList), 1, 'Work', '22222222-2222-4222-8222-222222222222', 1);
        """, blobs: [])

        let memberID = "aaaaaaaa-0000-4000-8000-000000000003"
        let secID = "33333333-3333-4333-8333-333333333333"
        let membershipsJSON = "{\"memberships\":[{\"memberID\":\"\(memberID)\","
            + "\"groupID\":\"\(secID)\",\"isObsolete\":false,\"modifiedOn\":100.0}]}"
        let orderJSON = """
        ["AAAAAAAA-0000-4000-8000-000000000003","AAAAAAAA-0000-4000-8000-000000000001"]
        """
        bindExec(handle, """
        INSERT INTO ZREMCDBASELIST (
            Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZISGROUP, ZPARENTLIST,
            ZCOLOR, ZBADGEEMBLEM, ZISPINNEDBYCURRENTUSER, ZSHARINGSTATUS,
            ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA, ZREMINDERIDSMERGEABLEORDERING_V2_JSON
        ) VALUES (
            11, \(entList), 1, 'Studio Ops', '11111111-1111-4111-8111-111111111111', 0, 10,
            'blue', 'briefcase', 1, 1, ?, ?
        );
        """, blobs: [(1, Data(membershipsJSON.utf8)), (2, Data(orderJSON.utf8))])

        bindExec(handle, """
        INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZISGROUP) VALUES
            (12, \(entList), 1, 'Backlog', 'CCCCCCCC-CCCC-4CCC-8CCC-CCCCCCCCCCCC', 0),
            (13, \(entList), 1, 'Archive', 'DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD', 0);
        INSERT INTO ZREMCDBASESECTION (Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZDISPLAYNAME, ZCREATIONDATE) VALUES
            (21, 1, 11, '33333333-3333-4333-8333-333333333333', 'Morning', 10.0),
            (22, 1, 11, '44444444-4444-4444-8444-444444444444', 'Deep Work', 20.0);
        """, blobs: [])
    }

    static func seedSmartListsAndSharees(_ handle: OpaquePointer) {
        let customJSON = Data(#"{"operation":"and","hashtags":["launch"],"flagged":1}"#.utf8)
        let archivedJSON = try? NSKeyedArchiver.archivedData(
            withRootObject: ["data": Data(#"{"operation":"or","priority":["high"]}"#.utf8)],
            requiringSecureCoding: false
        )
        bindExec(handle, """
        INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZSMARTLISTTYPE, ZPINNEDDATE)
        VALUES (30, \(entSmartList), 1, 'Today', '55555555-5555-4555-8555-555555555501',
                'com.apple.reminders.smartlist.today', 100.0);
        """, blobs: [])
        bindExec(handle, """
        INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZSMARTLISTTYPE, ZFILTERDATA)
        VALUES (31, \(entSmartList), 1, 'Launch Radar', '55555555-5555-4555-8555-555555555502',
                'com.apple.reminders.smartlist.custom', ?);
        """, blobs: [(1, customJSON)])
        if let archivedJSON {
            bindExec(handle, """
            INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZACCOUNT, ZNAME, ZCKIDENTIFIER, ZSMARTLISTTYPE, ZFILTERDATA)
            VALUES (32, \(entSmartList), 1, 'High Priority', '55555555-5555-4555-8555-555555555503',
                    'com.apple.reminders.smartlist.custom', ?);
            """, blobs: [(1, archivedJSON)])
        }
        bindExec(handle, """
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZDISPLAYNAME, ZADDRESS1, ZSTATUS, ZACCESSLEVEL)
        VALUES
            (50, \(entSharee), 11, '66666666-6666-4666-8666-666666666601',
             'Alex Rivera', 'mailto:alex@example.com', 1, 2),
            (51, \(entSharee), 11, '66666666-6666-4666-8666-666666666602',
             'Sam Patel', 'mailto:sam@example.com', 1, 2);
        """, blobs: [])
    }

    static func seedPrimaryReminders(
        _ handle: OpaquePointer,
        validSHA: String,
        tamperedSHA: String,
        oversizedSHA: String
    ) {
        let yesterday = appleTimestamp("2026-11-30T00:00:00Z")
        let today0900 = appleTimestamp("2026-12-01T09:00:00Z")
        let today1445 = appleTimestamp("2026-12-01T14:45:00Z")
        let todayAllDay = appleTimestamp("2026-12-01T00:00:00Z")
        let today1730 = appleTimestamp("2026-12-01T17:30:00Z")
        let nextMonth = appleTimestamp("2027-01-15T00:00:00Z")
        let tomorrow1000 = appleTimestamp("2026-12-02T10:00:00Z")
        let day7 = appleTimestamp("2026-12-07T00:00:00Z")
        let day8 = appleTimestamp("2026-12-08T00:00:00Z")
        let longNotes = String(repeating: "Actionable step detail. ", count: 26)
        let earlyJSON = Data(#"{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":1,"dueDateDeltaCount":-1}]}"#.utf8)

        bindExec(handle, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZACCOUNT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZNOTES,
            ZCOMPLETED, ZPRIORITY, ZFLAGGED, ZISURGENTSTATEENABLEDFORCURRENTUSER,
            ZDUEDATE, ZDISPLAYDATEDATE, ZALLDAY, ZPARENTREMINDER, ZDUEDATEDELTAALERTSDATA
        ) VALUES
            (101, 1, 1, 11, 'aaaaaaaa-0000-4000-8000-000000000001', 'Pay studio rent', 'Wire invoice',
             0, 1, 0, 0, \(yesterday), \(yesterday), 1, NULL, NULL),
            (102, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000002', 'Morning standup prep', 'Short note',
             0, 5, 0, 0, \(today0900), \(today0900), 0, NULL, NULL),
            (103, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000003', 'Send draft before 3pm', '\(longNotes)',
             0, 1, 1, 1, \(today1445), \(today1445), 0, NULL, ?),
            (104, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000004', 'Review lighting plot', NULL,
             0, 0, 0, 0, \(todayAllDay), \(todayAllDay), 1, NULL, NULL),
            (105, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000005', 'Evening wrap', NULL,
             0, 0, 0, 0, \(today1730), \(today1730), 0, NULL, NULL),
            (106, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000006', 'Quarterly roadmap', NULL,
             0, 0, 0, 0, \(nextMonth), \(nextMonth), 1, NULL, NULL),
            (107, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000007', 'Tomorrow rehearsal', 'Stage A',
             0, 0, 0, 0, \(tomorrow1000), \(tomorrow1000), 0, NULL, NULL),
            (108, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000008', 'Day 7 check-in', NULL,
             0, 0, 0, 0, \(day7), \(day7), 1, NULL, NULL),
            (109, 1, 1, 11, 'AAAAAAAA-0000-4000-8000-000000000009', 'Day 8 check-in', NULL,
             0, 0, 0, 0, \(day8), \(day8), 1, NULL, NULL),
            (110, 1, 1, 11, 'BBBBBBBB-0000-4000-8000-000000000001', 'Check dimmer pack', NULL,
             0, 0, 0, 0, NULL, NULL, 0, 104, NULL),
            (111, 1, 1, 11, 'BBBBBBBB-0000-4000-8000-000000000002', 'Print cue sheet', NULL,
             1, 0, 0, 0, NULL, NULL, 0, 104, NULL),
            (112, 1, 1, 11, 'BBBBBBBB-0000-4000-8000-000000000003', 'Draft Café budget', 'Menu options',
             0, 0, 0, 0, \(todayAllDay), \(todayAllDay), 1, 106, NULL);
        """, blobs: [(1, earlyJSON)])
        seedTagsLinksAndAttachments(handle, validSHA: validSHA, tamperedSHA: tamperedSHA, oversizedSHA: oversizedSHA)
    }

    private static func seedTagsLinksAndAttachments(
        _ handle: OpaquePointer,
        validSHA: String,
        tamperedSHA: String,
        oversizedSHA: String
    ) {
        bindExec(handle, """
        INSERT INTO ZREMCDHASHTAGLABEL (Z_PK, ZNAME) VALUES (1, 'launch'), (2, 'finance');
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER3, ZHASHTAGLABEL, ZNAME) VALUES
            (201, \(entHashtag), 103, 1, 'launch'),
            (202, \(entHashtag), 101, 2, 'finance');
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER2, ZURL)
        VALUES (210, \(entURLAttachment), 103, 'https://example.com/spec');
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER2, ZFILENAME, ZUTI, ZFILESIZE, ZWIDTH, ZHEIGHT, ZSHA512SUM)
        VALUES
            (220, \(entImageAttachment), 107, 'stage-diagram.png', 'public.png', 12, 64, 64, '\(validSHA)'),
            (221, \(entImageAttachment), 107, 'tampered.png', 'public.png', 15, 64, 64, '\(tamperedSHA)'),
            (222, \(entImageAttachment), 107, 'huge.png', 'public.png', 16777280, 1024, 1024, '\(oversizedSHA)');
        """, blobs: [])
    }

    static func seedBacklogAndTemplates(_ handle: OpaquePointer) {
        for index in 1...26 {
            let uuid = String(format: "EEEEEEEE-0000-4000-8000-%012d", index)
            let rowPK = 300 + index
            bindExec(handle, """
            INSERT INTO ZREMCDREMINDER (Z_PK, Z_ENT, ZACCOUNT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED)
            VALUES (\(rowPK), 1, 1, 12, '\(uuid)', 'Backlog task \(index)', 0);
            """, blobs: [])
        }
        bindExec(handle, """
        INSERT INTO ZREMCDREMINDER (Z_PK, Z_ENT, ZACCOUNT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED)
        VALUES (399, 1, 1, 13, 'FFFFFFFF-0000-4000-8000-000000000399', 'Archived secret task', 0);
        INSERT INTO ZREMCDTEMPLATE (Z_PK, ZNAME, ZCKIDENTIFIER, ZCOLOR, ZBADGEEMBLEM, ZCREATIONDATE)
        VALUES (1, 'Release Checklist', '77777777-7777-4777-8777-777777777777', 'green', 'checkmark', 50.0);
        INSERT INTO ZREMCDBASESECTION (Z_PK, Z_ENT, ZTEMPLATE, ZCKIDENTIFIER, ZDISPLAYNAME, ZCREATIONDATE) VALUES
            (41, 1, 1, '77777777-7777-4777-8777-000000000001', 'Preflight', 51.0),
            (42, 1, 1, '77777777-7777-4777-8777-000000000002', 'Rollout', 52.0);
        INSERT INTO ZREMCDSAVEDREMINDER (Z_PK, ZTEMPLATE, ZTITLE, ZCKIDENTIFIER) VALUES
            (1, 1, 'Tag release', '77777777-7777-4777-8777-000000000011'),
            (2, 1, 'Publish notes', '77777777-7777-4777-8777-000000000012');
        """, blobs: [])
    }
}
