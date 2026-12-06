import Foundation
import SmithCore
import CobbleReminders
import SQLite3
import Testing

struct RemindersReadsUnitTests {
    @Test func allDayUTCStoragePreservesTheWesternCalendarDay() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let date = try #require(ISO8601DateFormatter().date(from: "2026-12-01T17:00:00Z"))
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let service = RemindersReadService(
            storesDirectory: fixture.storesDir, timeZone: zone, now: { date },
            permissions: { (.granted, .denied) }
        )
        #expect(try service.today().results.first { $0.title == "Review lighting plot" }?.dueDate == "2026-12-01")
        #expect(try service.overdue().results.allSatisfy { $0.title != "Review lighting plot" })
    }

    @Test func explicitBlockedListStaysBlockedWithAllLists() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(
            storesDirectory: fixture.storesDir,
            config: .init(lists: ["Studio Ops"], excludeLists: ["dddddddd-dddd-4ddd-8ddd-dddddddddddd"]),
            permissions: { (.granted, .denied) }
        )
        #expect(try service.lists().results.map(\.title) == ["Studio Ops"])
        #expect(try service.lists(includeAll: true).results.map(\.title).contains("Backlog"))
        #expect(!(try service.lists(includeAll: true).results.contains { $0.title == "Archive" }))
        #expect(try service.list(options: .init(allLists: true)).results.allSatisfy { $0.listTitle != "Archive" })
        #expect(throws: SmithError.self) {
            try service.list(options: .init(list: "Archive", allLists: true))
        }
    }

    @Test func clearedSectionMembershipNullGroupIDPreservesSiblingSections() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try seed(fixture, """
        UPDATE ZREMCDBASELIST SET ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA =
            '{"memberships":[{"memberID":"AAAAAAAA-0000-4000-8000-000000000003",'
            || '"groupID":"33333333-3333-4333-8333-333333333333","modifiedOn":20},'
            || '{"memberID":"AAAAAAAA-0000-4000-8000-000000000001","groupID":null,"modifiedOn":30}]}'
        WHERE Z_PK = 11;
        """)
        let service = reader(fixture)
        let kept = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000003").results.first)
        let cleared = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000001").results.first)
        #expect(kept.section?.title == "Morning")
        #expect(cleared.section == nil)
    }

    @Test func groupsAndStoredSectionOrderingUseCanonicalIDs() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try seed(fixture, """
        INSERT OR REPLACE INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZNAME, ZCKIDENTIFIER, ZISGROUP)
        VALUES (10, 103, 'Work', '22222222-2222-4222-8222-222222222222', 1);
        ALTER TABLE ZREMCDBASELIST ADD COLUMN Z_FOK_PARENTLIST INTEGER;
        UPDATE ZREMCDBASELIST SET ZPARENTLIST = 10, Z_FOK_PARENTLIST = 100 WHERE Z_PK = 11;
        UPDATE ZREMCDBASELIST SET ZPARENTLIST = 10, Z_FOK_PARENTLIST = 200 WHERE Z_PK = 12;
        ALTER TABLE ZREMCDBASELIST ADD COLUMN ZSECTIONIDSORDERINGASDATA BLOB;
        UPDATE ZREMCDBASELIST SET ZSECTIONIDSORDERINGASDATA =
            '{"orderedIdentifiers":["44444444-4444-4444-8444-444444444444"]}' WHERE Z_PK = 11;
        INSERT OR REPLACE INTO ZREMCDBASESECTION (Z_PK, ZLIST, ZCKIDENTIFIER, ZDISPLAYNAME, ZCREATIONDATE) VALUES
            (21, 11, '33333333-3333-4333-8333-333333333333', 'Morning', 10),
            (22, 11, '44444444-4444-4444-8444-444444444444', 'Deep Work', 20);
        """)
        let service = reader(fixture)
        let group = try #require(try service.groups().results.first)
        #expect(group.childListTitles == ["Backlog", "Studio Ops"])
        #expect(try service.sections(list: "Studio Ops").results.map(\.title) == ["Deep Work", "Morning"])
        let draft = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000003").results.first)
        #expect(draft.section?.title == "Morning")
    }

    @Test func WALObjectsUseTheDiscoveredRelationshipColumns() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try seed(fixture, """
        ALTER TABLE ZREMCDOBJECT ADD COLUMN ZREMINDER9 INTEGER;
        DELETE FROM ZREMCDOBJECT WHERE Z_PK IN (201, 202, 210);
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER9, ZHASHTAGLABEL) VALUES
            (201, 128, 103, 1), (202, 128, 101, 2);
        INSERT INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER2, ZURL)
        VALUES (210, 141, 103, 'https://example.com/spec');
        """)
        let service = reader(fixture)
        let draft = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000003").results.first)
        #expect(draft.tags == ["launch"])
        #expect(draft.richLinks == ["https://example.com/spec"])
        #expect(draft.urgent == true)
        #expect(draft.earlyReminders?.first?.label == "1 hour before")
        #expect(try service.tags().results.map(\.name) == ["finance", "launch"])
    }

    @Test func onlyMatchingAttachmentBytesWithinTheLimitAreVerified() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let validURL = URL(fileURLWithPath: fixture.validAttachmentPath)
        let validDigest = validURL.deletingPathExtension().lastPathComponent
        let other = try FileManager.default.contentsOfDirectory(at: validURL.deletingLastPathComponent(),
                                                              includingPropertiesForKeys: [.fileSizeKey])
        let oversized = try #require(try other.first { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            > 16 * 1_024 * 1_024 })
        let hugeDigest = oversized.deletingPathExtension().lastPathComponent
        try seed(fixture, """
        INSERT OR REPLACE INTO ZREMCDOBJECT (Z_PK, Z_ENT, ZREMINDER2, ZFILENAME, ZUTI, ZSHA512SUM) VALUES
            (220, 142, 107, 'stage-diagram.png', 'public.png', '\(validDigest)'),
            (221, 142, 107, 'tampered.png', 'public.png', '\(String(repeating: "ab", count: 64))'),
            (222, 142, 107, 'huge.png', 'public.png', '\(hugeDigest)');
        """)
        let rehearsal = try #require(try reader(fixture).get(id: "AAAAAAAA-0000-4000-8000-000000000007").results.first)
        let attachments = rehearsal.attachments ?? []
        #expect(attachments.count == 3)
        let verified = attachments.filter(\.verified)
        #expect(verified.map(\.path) == [fixture.validAttachmentPath])
        #expect(attachments.filter { !$0.verified }.allSatisfy { $0.path == nil })
    }

    @Test func templateSummariesCountSavedItemsAndSections() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try seed(fixture, """
        INSERT OR REPLACE INTO ZREMCDTEMPLATE (Z_PK, ZNAME, ZCKIDENTIFIER)
        VALUES (1, 'Release Checklist', '77777777-7777-4777-8777-777777777777');
        INSERT OR REPLACE INTO ZREMCDBASESECTION (Z_PK, ZTEMPLATE, ZCKIDENTIFIER, ZDISPLAYNAME) VALUES
            (41, 1, '77777777-7777-4777-8777-000000000001', 'Preflight'),
            (42, 1, '77777777-7777-4777-8777-000000000002', 'Rollout');
        INSERT OR REPLACE INTO ZREMCDSAVEDREMINDER (Z_PK, ZTEMPLATE, ZTITLE) VALUES
            (1, 1, 'Tag release'), (2, 1, 'Publish notes');
        """)
        let template = try #require(try reader(fixture).templates().results.first)
        #expect(template.sectionCount == 2)
        #expect(template.itemCount == 2)
    }

    @Test func bothSmartListFilterFormatsAreDecoded() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let lists = try reader(fixture).smartLists(view: .full).results
        #expect(lists.first { $0.title == "Launch Radar" }?.filterEncoding == "json")
        #expect(lists.first { $0.title == "High Priority" }?.filterEncoding == "keyed_archive_json")
        #expect(lists.first { $0.title == "High Priority" }?.filterSummary?.contains("high") == true)
    }

    @Test func unreadableSiblingStoreReportsPartialSQLiteCoverage() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let badStore = "Data-unreadable.sqlite"
        try Data("This is not a SQLite database.".utf8).write(to: fixture.storesDir.appendingPathComponent(badStore))
        let page = try reader(fixture).lists()
        #expect(page.resolvedExitCode == .success && page.extras.fidelity == nil)
        #expect(page.extras.storesSkipped == [badStore] && page.outcome.warnings?.isEmpty == false)

        try FileManager.default.removeItem(at: fixture.storesDir.appendingPathComponent("Data-account1.sqlite"))
        #expect {
            _ = try reader(fixture).lists()
        } throws: { ($0 as? SmithError)?.code == "reminders_store_unreadable" }
    }

    @Test func emptyReadableStoreDirectoryCompletedSubtaskWindowAndDirectArchiveDataWork() throws {
        let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        let emptyOut = try RemindersReadService(storesDirectory: emptyDir, permissions: { (.granted, .denied) }).lists()
        #expect(emptyOut.extras.fidelity == nil && emptyOut.results.isEmpty)

        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let fmt = ISO8601DateFormatter()
        let childDue = Int(try #require(fmt.date(from: "2026-12-03T00:00:00Z")).timeIntervalSinceReferenceDate)
        try seed(fixture, "INSERT INTO ZREMCDREMINDER (Z_PK,Z_ENT,ZLIST,ZCKIDENTIFIER,ZTITLE,ZCOMPLETED,ZDUEDATE,"
            + "ZALLDAY,ZPARENTREMINDER) VALUES (199,105,11,'BBBBBBBB-0000-4000-8000-000000000099','Done',1,"
            + "\(childDue),1,106);")
        let fixedNow = try #require(fmt.date(from: "2026-12-01T14:20:00Z"))
        let weekService = RemindersReadService(
            storesDirectory: fixture.storesDir, timeZone: .gmt, now: { fixedNow }, permissions: { (.granted, .denied) }
        )
        #expect(try weekService.week(options: .init(includeCompleted: true)).results.map(\.id)
            .contains("BBBBBBBB-0000-4000-8000-000000000099"))

        let directArchive: [String: Any] = [
            "$archiver": "NSKeyedArchiver", "$version": 100_000, "$top": ["root": ["CF$UID": 1]],
            "$objects": ["$null", ["data": ["CF$UID": 2]], Data(#"{"flagged":1}"#.utf8)]
        ]
        let rawArchive = try PropertyListSerialization.data(
            fromPropertyList: directArchive, format: .binary, options: 0
        )
        let hexArchive = rawArchive.map { String(format: "%02x", $0) }.joined()
        try seed(fixture, """
        INSERT INTO ZREMCDBASELIST (Z_PK, Z_ENT, ZNAME, ZCKIDENTIFIER, ZSMARTLISTTYPE, ZFILTERDATA) VALUES (
            19, 104, 'Flagged Direct Archive', 'EEEEEEEE-0000-4000-8000-000000000019',
            'com.apple.reminders.smartlist.custom', X'\(hexArchive)');
        """)
        let decoded = try reader(fixture).smartLists(view: .full).results.first { $0.title == "Flagged Direct Archive" }
        #expect(decoded?.filterEncoding == "keyed_archive_json" && decoded?.filterSummary?.contains("flagged") == true)
    }

    private func seed(_ fixture: RemindersSQLiteFixtureBuilder.FixturePaths, _ sql: String) throws {
        var connection: OpaquePointer?
        let store = fixture.storesDir.appendingPathComponent("Data-account1.sqlite")
        let status = sqlite3_open_v2(store.path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        #expect(status == SQLITE_OK)
        RemindersSQLiteFixtureBuilder.exec(try #require(connection), sql)
    }

    private func reader(_ fixture: RemindersSQLiteFixtureBuilder.FixturePaths) -> RemindersReadService {
        RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) })
    }
}
