import Foundation
import SmithCore
@testable import CobbleReminders
import Testing

struct RemindersTargetedGetTests {
    private func hydrated(_ identifier: String, in fixture: RemindersSQLiteFixtureBuilder.FixturePaths) throws
        -> Set<String> {
        let reader = RemindersSQLiteReader(url: fixture.storesDir.appendingPathComponent("Data-account1.sqlite"),
                                           dates: RemindersReadDates(timeZone: .gmt))
        let snapshot = try reader.read(.reminders, window: nil, target: try RemindersIdentifier.Query(identifier))
        return Set(snapshot.reminders.map(\.id))
    }

    @Test func fullUUIDHydratesOnlyTheTargetAndItsOpenSubtasks() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        #expect(try hydrated("aaaaaaaa-0000-4000-8000-000000000004", in: fixture) == [
            "AAAAAAAA-0000-4000-8000-000000000004", "BBBBBBBB-0000-4000-8000-000000000001"
        ])
    }

    @Test func prefixHydratesOnlyMatchingReminders() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        #expect(try hydrated("BBBBBBBB", in: fixture) == [
            "BBBBBBBB-0000-4000-8000-000000000001", "BBBBBBBB-0000-4000-8000-000000000002",
            "BBBBBBBB-0000-4000-8000-000000000003"
        ])
    }

    @Test func getKeepsSubtasksCompletedTargetsAmbiguityAndExclusions() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) })
        let parent = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000004").results.first)
        #expect(parent.subtasks.map(\.id) == ["BBBBBBBB-0000-4000-8000-000000000001"])
        let completed = try service.get(id: "BBBBBBBB-0000-4000-8000-000000000002").results
        #expect(completed.map(\.completed) == [true])
        let ambiguous = try #require(throws: SmithError.self) { try service.get(id: "BBBBBBBB") }
        #expect(ambiguous.code == "ambiguous_target")
        #expect(ambiguous.candidates?.count == 3)
        let excluded = RemindersReadService(
            storesDirectory: fixture.storesDir,
            config: .init(excludeLists: ["dddddddd-dddd-4ddd-8ddd-dddddddddddd"]), permissions: { (.granted, .denied) }
        )
        #expect(throws: SmithError.self) { try excluded.get(id: "FFFFFFFF-0000-4000-8000-000000000399") }
    }
}
