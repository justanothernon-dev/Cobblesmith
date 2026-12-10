@testable import CobbleReminders
import Foundation
import SQLite3
import SmithCore
import Testing

struct RemindersLazyAlertEdgeTests {
    @Test func signedDeltasHaveIdenticalJSONOnSQLiteReadsAndWriteReceipts() async throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        try seedSignedDeltas(fixture)
        let output = try RemindersReadService(
            storesDirectory: fixture.storesDir, timeZone: .gmt, permissions: { (.granted, .denied) }
        ).get(id: "AAAAAAAA-0000-4000-8000-000000000003")
        let read = try #require(output.results.first)

        let native = makeNativeReminder()
        native.setValue([["unit": 1, "count": -1], ["unit": 0, "count": 15], ["unit": 0, "count": 0]],
                        forKey: "earlyReminderDeltas")
        native.setValue(DateComponents(
            timeZone: TimeZone(secondsFromGMT: -18_000), year: 2026, month: 12, day: 1, hour: 9, minute: 45
        ) as NSDateComponents, forKey: "dueDateComponents")
        let store = FakeRemindersStore()
        store.readback = native.record(listTitle: "Studio Ops", account: "iCloud", parentTitle: nil)
        let write = try await writeService(store).update(.init(
            targetId: FakeRemindersStore.task, newTitle: "Fixture task"
        ))

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let expected = [
            ReminderEarlyAlertRecord(unit: "hour", value: 1, label: "1 hour before"),
            .init(unit: "minute", value: 15, label: "15 minutes after"),
            .init(unit: "minute", value: 0, label: "at due time")
        ]
        let receipt = try #require(write.results.first)
        #expect(try encoder.encode(read.earlyReminders) == encoder.encode(expected))
        #expect(try encoder.encode(receipt.reminder?.earlyReminders) == encoder.encode(expected))
        #expect(read.dueDate == "2026-12-01T14:45:00Z" && receipt.due == read.dueDate)
    }

    private func seedSignedDeltas(_ fixture: RemindersSQLiteFixtureBuilder.FixturePaths) throws {
        let url = fixture.storesDir.appendingPathComponent("Data-account1.sqlite")
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        RemindersSQLiteFixtureBuilder.exec(try #require(database), """
            UPDATE ZREMCDREMINDER SET ZDUEDATEDELTAALERTSDATA = CAST(
              '{"dueDateDeltaAlerts":[{"dueDateDeltaUnit":1,"dueDateDeltaCount":-1},
              {"dueDateDeltaUnit":0,"dueDateDeltaCount":15},{"dueDateDeltaUnit":0,"dueDateDeltaCount":0}]}' AS BLOB)
            WHERE Z_PK = 103
            """)
    }
}
