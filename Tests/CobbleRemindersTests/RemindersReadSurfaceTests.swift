import CobbleReminders
import Foundation
import SmithCore
import Testing

/// `list` time selection and paging, `get` payload trims, and `deleted` paging.
struct RemindersReadSurfaceTests {
    private static func service(_ fixture: RemindersSQLiteFixtureBuilder.FixturePaths) throws -> RemindersReadService {
        try RemindersWindowTestSupport.service(fixture, nowISO: "2026-12-01T14:20:00Z")
    }

    // Proves --window, --overdue, and --from/--to are exclusive and --from needs --to (exit 2).
    @Test func timeSelectionsAreExclusive() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = try Self.service(fixture)
        let cases: [(RemindersReadOptions, String)] = [
            (.init(window: .today, overdue: true), "conflicting_window"),
            (.init(window: .days(3), from: "2026-12-01", end: "2026-12-02"), "conflicting_window"),
            (.init(overdue: true, from: "2026-12-01", end: "2026-12-02"), "conflicting_window"),
            (.init(from: "2026-12-01"), "invalid_window")
        ]
        for (options, code) in cases {
            let error = #expect(throws: SmithError.self) { try service.list(options: options) }
            #expect(error?.code == code && error?.exitCode == .usageError)
        }
    }

    // Proves <N>h is a rolling window from now and reports its kind on line 1.
    @Test func hourWindowRollsFromNow() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY) VALUES
            (601, 1, 11, '30000000-0000-4000-8000-000000000601', 'In ninety minutes', 0,
             \(RemindersWindowTestSupport.appleTimestamp("2026-12-01T15:50:00Z")), 0),
            (602, 1, 11, '30000000-0000-4000-8000-000000000602', 'In five hours', 0,
             \(RemindersWindowTestSupport.appleTimestamp("2026-12-01T19:20:00Z")), 0);
        """)
        let service = try Self.service(fixture)
        let twoHours = try service.list(options: .init(window: .hours(2)))
        #expect(twoHours.extras.window?.kind == "2h")
        #expect(twoHours.extras.window?.start == "2026-12-01T14:20:00Z")
        let ids = twoHours.results.map(\.id)
        #expect(ids.contains("30000000-0000-4000-8000-000000000601"))
        #expect(!ids.contains("30000000-0000-4000-8000-000000000602"))
        #expect(try service.list(options: .init(window: .days(7))).extras.window?.kind == "7d")
    }

    // Proves --state completed returns only completed Reminders and --parent lists one parent's Subtasks.
    @Test func stateAndParentFilters() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = try Self.service(fixture)
        let completed = try service.list(options: .init(state: .completed, limit: 500)).results
        #expect(!completed.isEmpty && completed.allSatisfy { $0.completed == true })
        let children = try service.list(options: .init(state: .all, parent: "AAAAAAAA-0000-4000-8000-000000000004"))
        #expect(children.results.map(\.id) == [
            "BBBBBBBB-0000-4000-8000-000000000001", "BBBBBBBB-0000-4000-8000-000000000002"
        ])
    }

    // Proves --parent with a window finds Subtasks in the window even when their parent falls outside it.
    @Test func parentFilterWorksWhenParentIsOutsideTheWindow() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let stamp = RemindersWindowTestSupport.appleTimestamp
        try RemindersWindowTestSupport.seed(fixture, """
        INSERT INTO ZREMCDREMINDER (
            Z_PK, Z_ENT, ZLIST, ZCKIDENTIFIER, ZTITLE, ZCOMPLETED, ZDUEDATE, ZALLDAY, ZPARENTREMINDER
        ) VALUES
            (611, 1, 11, '30000000-0000-4000-8000-000000000611', 'Later parent', 0,
             \(stamp("2027-02-01T00:00:00Z")), 1, NULL),
            (612, 1, 11, '30000000-0000-4000-8000-000000000612', 'Child due today', 0,
             \(stamp("2026-12-01T00:00:00Z")), 1, 611);
        """)
        let service = try Self.service(fixture)
        for options in [
            RemindersReadOptions(parent: "30000000-0000-4000-8000-000000000611", window: .today),
            RemindersReadOptions(parent: "30000000-0000-4000-8000-000000000611".lowercased(), window: .days(3))
        ] {
            #expect(try service.list(options: options).results.map(\.id) == ["30000000-0000-4000-8000-000000000612"])
        }
    }

    // Proves get drops the duplicate section.listId and the deterministic deepLink from its JSON.
    @Test func getDropsSectionListIdAndDeepLink() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let rendered = try Self.service(fixture).get(id: "AAAAAAAA-0000-4000-8000-000000000003").renderOutcomePage()
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        let item = try #require((root["results"] as? [[String: Any]])?.first)
        let section = try #require(item["section"] as? [String: Any])
        #expect(section["title"] as? String == "Morning" && section["listId"] == nil)
        #expect(item["listId"] != nil && item["deepLink"] == nil)
    }

    // Proves deleted pages with --limit and --cursor instead of returning everything at once.
    @Test func deletedPagesWithCursor() throws {
        let trash = (1...3).map {
            DeletedReminderRecord(id: "DDDDDDDD-0000-4000-8000-00000000000\($0)", title: "Gone \($0)")
        }
        let service = RemindersReadService(permissions: { (.granted, .granted) }, deleted: { trash })
        let first = try service.deleted(limit: 2)
        #expect(first.results.count == 2 && first.outcome.nextCursor == trash[1].id)
        let second = try service.deleted(limit: 2, cursor: first.outcome.nextCursor)
        #expect(second.results.map(\.id) == [trash[2].id] && second.outcome.nextCursor == nil)
    }
}
