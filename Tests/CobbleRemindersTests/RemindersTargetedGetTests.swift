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

    // Proves get hydrates only the target and its Subtasks, open and completed.
    @Test func fullUUIDHydratesOnlyTheTargetAndItsSubtasks() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        #expect(try hydrated("aaaaaaaa-0000-4000-8000-000000000004", in: fixture) == [
            "AAAAAAAA-0000-4000-8000-000000000004", "BBBBBBBB-0000-4000-8000-000000000001",
            "BBBBBBBB-0000-4000-8000-000000000002"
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
        // get lists every Subtask, marking completed ones.
        #expect(parent.subtasks?.map(\.id) == [
            "BBBBBBBB-0000-4000-8000-000000000001", "BBBBBBBB-0000-4000-8000-000000000002"
        ])
        #expect(parent.subtasks?.map { $0.completed == true } == [false, true])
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

    // MARK: - Targeted SQL

    /// Reads one target with every SQL statement recorded, applying list visibility like `reminders get`.
    private func traced(
        _ identifier: String, in fixture: RemindersSQLiteFixtureBuilder.FixturePaths,
        visible: @escaping (ReminderListRecord) -> Bool = { _ in true }
    ) throws -> (records: [ReminderRecord], statements: [String]) {
        let log = StatementLog()
        let reader = RemindersSQLiteReader(url: fixture.storesDir.appendingPathComponent("Data-account1.sqlite"),
                                           dates: RemindersReadDates(timeZone: .gmt), trace: log.append)
        let snapshot = try reader.read(.reminders, window: nil, target: try RemindersIdentifier.Query(identifier),
                                       visibleList: visible)
        return (snapshot.reminders, log.statements)
    }

    /// Every Reminder and owned-object read is filtered by a bound key or identifier, never a full scan.
    private func expectTargeted(_ statements: [String]) {
        let scoped = statements.filter { $0.contains("FROM ZREMCDREMINDER") || $0.contains("FROM ZREMCDOBJECT") }
        #expect(!scoped.isEmpty)
        for statement in scoped {
            #expect(statement.contains("?"), "unfiltered: \(statement)")
        }
        for statement in statements where statement.contains("ZNOTES") {
            #expect(statement.contains("Z_PK = ?") || statement.contains("ZPARENTREMINDER = ?"),
                    "full columns read without a resolved key: \(statement)")
        }
    }

    @Test func fullUUIDReadQueriesOnlyTheTargetParentAndOpenSubtasks() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let (records, statements) = try traced("bbbbbbbb-0000-4000-8000-000000000001", in: fixture)
        expectTargeted(statements)
        let child = try #require(records.first)
        #expect(records.map(\.id) == ["BBBBBBBB-0000-4000-8000-000000000001"])
        #expect(child.parentTitle == "Review lighting plot")
        #expect(child.parentId == "AAAAAAAA-0000-4000-8000-000000000004")
    }

    @Test func prefixReadResolvesBeforeHydratingNotesTagsLinksAndAlerts() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let (records, statements) = try traced("AAAAAAAA000040008000000000000003", in: fixture)
        expectTargeted(statements)
        let record = try #require(records.first)
        #expect(records.count == 1)
        #expect(record.notes == String(repeating: "Actionable step detail. ", count: 26))
        #expect(record.tags == ["launch"])
        #expect(record.richLinks == ["https://example.com/spec"])
        #expect(record.earlyReminders?.map(\.label) == ["1 hour before"])
    }

    @Test func prefixReadHydratesAttachments() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let (records, statements) = try traced("AAAAAAAA000040008000000000000007", in: fixture)
        expectTargeted(statements)
        #expect(records.first?.attachments?.map(\.filename) == ["stage-diagram.png", "tampered.png", "huge.png"])
    }

    @Test func ambiguousPrefixHydratesNothingAndHiddenListsDoNotCount() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let ambiguous = try traced("BBBBBBBB", in: fixture)
        #expect(ambiguous.records.count == 3)
        #expect(!ambiguous.statements.contains { $0.contains("ZNOTES") })

        let hidden = try traced("FFFFFFFF", in: fixture) { $0.title != "Archive" }
        #expect(hidden.records.isEmpty)
        #expect(!hidden.statements.contains { $0.contains("ZNOTES") })
    }

    @Test func getReturnsFullRecordsAndJoinsParentAndListTitles() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) })
        let record = try #require(try service.get(id: "AAAAAAAA000040008000000000000003").results.first)
        #expect(record.tags == ["launch"] && record.notes?.count == 24 * 26)
        let child = try #require(try service.get(id: "BBBBBBBB-0000-4000-8000-000000000001").results.first)
        #expect(child.parentTitle == "Review lighting plot")

        #expect(child.listTitle == "Studio Ops" && child.account == "iCloud")
        #expect(child.parentTitle != child.listTitle)
    }
}

private final class StatementLog: @unchecked Sendable {
    private(set) var statements: [String] = []
    func append(_ statement: String) { statements.append(statement) }
}

extension RemindersTargetedGetTests {
    @Test func readTargetsUseCaseInsensitiveAccountsAndSpecificNotFoundCodes() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) })
        let list = try service.list(options: .init(list: "Studio Ops", account: "IcLoUD"))
        #expect(list.results.isEmpty == false && list.results.allSatisfy { $0.account == "iCloud" })
        let sections = try service.list(options: .init(list: "Studio Ops", account: "ICLOUD", section: "Morning"))
        #expect(sections.results.allSatisfy { $0.section?.title == "Morning" })
        let calls: [(String, () throws -> Void)] = [
            ("reminder_not_found", { _ = try service.get(id: FakeRemindersStore.missing) }),
            ("list_not_found", { _ = try service.list(options: .init(list: "Missing")) }),
            ("section_not_found", { _ = try service.list(options: .init(list: "Studio Ops", section: "Missing")) }),
            ("account_not_found", { _ = try service.list(options: .init(list: "Studio Ops", account: "Missing")) })
        ]
        for (code, call) in calls {
            let error = #expect(throws: SmithError.self) { try call() }
            #expect(error?.code == code && error?.exitCode.rawValue == 3)
        }
    }

    @Test func writeTargetsUseSpecificNotFoundCodes() async {
        let store = FakeRemindersStore()
        let service = writeService(store)
        await reminderError("reminder_not_found", .notFound) {
            _ = try await service.delete(targets: [FakeRemindersStore.missing])
        }
        await reminderError("list_not_found", .notFound) { _ = try await service.deleteList(target: "") }
        await reminderError("section_not_found", .notFound) {
            _ = try await service.deleteSection(target: "Missing", list: "Studio Ops")
        }
        await reminderError("group_not_found", .notFound) { _ = try await service.deleteGroup(target: "Missing") }
        await reminderError("account_not_found", .notFound) {
            _ = try await service.create(.init(title: "Task", list: "Studio Ops", account: "Missing"))
        }
        #expect(store.mutations.isEmpty && !store.operations.contains { $0.hasPrefix("delete") })
    }
}
