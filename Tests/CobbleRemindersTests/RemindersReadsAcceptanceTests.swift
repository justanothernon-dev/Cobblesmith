import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders SQLite Reads, Windows, and Permission Matrix Acceptance")
struct RemindersReadsAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test func sqliteReadsNeedOnlyFullDiskAccess() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(
            storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) },
            deleted: { Issue.record("Recently Deleted must not run without Reminders access"); return [] }
        )
        #expect(try service.sidebarLists().resolvedExitCode == .success)
        #expect(throws: SmithError.self) { _ = try service.deleted() }
    }

    @Test(arguments: [RemindersAccessStatus.granted, .notDetermined])
    func everySQLiteReadFailsClosedWithoutFullDiskAccess(access: RemindersAccessStatus) throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.denied, access) })
        let windows: [RemindersReadOptions] = [
            .init(window: .today), .init(window: .tomorrow), .init(window: .days(30)), .init(window: .hours(2)),
            .init(window: .now), .init(overdue: true), .init(from: "2026-12-01", end: "2026-12-02"),
            .init(query: "fixture"), .init()
        ]
        let calls: [(String, () throws -> Void)] = windows.map { options in
            ("list", { _ = try service.list(options: options) })
        } + [
            ("get", { _ = try service.get(id: FakeRemindersStore.task) }),
            ("sidebar", { _ = try service.sidebar() }),
            ("tags", { _ = try service.tags() }), ("sharees", { _ = try service.sharees(list: "Studio Ops") })
        ]
        for (command, call) in calls {
            #expect(throws: SmithError.self, Comment(rawValue: command), performing: call).map { error in
                #expect(error.code == "full_disk_access_required" && error.exitCode == .permissionOrGuardBlocked)
                #expect(error.remediation?.contains("Full Disk Access") == true)
                #expect(error.remediation?.contains("System Settings") == true)
            }
        }
    }

    @Test("Date windows enforce overdue earlier-today, now next-hour, <N>d, and --from/--to")
    func dateWindowsAndOverdueNowSemantics() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = Self.makeSQLiteService(fixture: fixture)

        let overdueDefault = try service.list(options: .init(overdue: true)).results.map(\.id)
        #expect(overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000001"))
        #expect(overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000002"))
        #expect(!overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000003"))
        #expect(!overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000004"))

        let nowIds = try service.list(options: .init(window: .now)).results.map(\.id)
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000001"))
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000002"))
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000003"))
        #expect(!nowIds.contains("AAAAAAAA-0000-4000-8000-000000000004"))
        #expect(!nowIds.contains("AAAAAAAA-0000-4000-8000-000000000005"))

        let todayOut = try service.list(options: .init(window: .today)).results
        let standaloneSubtask = todayOut.first { $0.id == "BBBBBBBB-0000-4000-8000-000000000003" }
        #expect(standaloneSubtask?.parentId == "AAAAAAAA-0000-4000-8000-000000000006")
        #expect(standaloneSubtask?.parentTitle == "Quarterly roadmap")

        let tomorrowIds = try service.list(options: .init(window: .tomorrow)).results.map(\.id)
        #expect(tomorrowIds == ["AAAAAAAA-0000-4000-8000-000000000007"])
        let weekIds = try service.list(options: .init(window: .days(7))).results.map(\.id)
        #expect(weekIds.contains("AAAAAAAA-0000-4000-8000-000000000008"))
        #expect(!weekIds.contains("AAAAAAAA-0000-4000-8000-000000000009"))
        let tenDayIds = try service.list(options: .init(window: .days(10))).results.map(\.id)
        #expect(tenDayIds.contains("AAAAAAAA-0000-4000-8000-000000000009"))
        #expect(try service.list(options: .init(from: "2026-12-08", end: "2026-12-10")).results.count == 1)
    }

    @Test("Inline notes truncation, inline Subtasks, 25-item pagination, SHA-512 attachments, and containers")
    func inlineNotesSubtasksPaginationAttachmentsAndContainers() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = Self.makeSQLiteService(fixture: fixture)

        let todayItems = try service.list(options: .init(window: .today)).results
        let draftItem = todayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000003" }
        #expect((draftItem?.notes?.count ?? 0) <= 501 && draftItem?.notes?.hasSuffix("…") == true)
        #expect(draftItem?.notesTruncated == true)
        #expect(draftItem?.section?.title == "Morning" && draftItem?.tags == ["launch"])
        #expect(draftItem?.richLinks == nil && draftItem?.urgent == true)

        // The compact list shape carries open Subtasks inline, so their IDs stay visible without a get.
        let lighting = todayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000004" }
        #expect(lighting?.subtasks?.map(\.title) == ["Check dimmer pack"] && lighting?.openSubtaskCount == nil)

        let fullDetail = try service.get(id: "aaaaaaaa-0000-4000-8000-000000000003").results.first
        #expect(fullDetail?.id == "AAAAAAAA-0000-4000-8000-000000000003")
        #expect((fullDetail?.notes?.count ?? 0) > 500 && fullDetail?.notesTruncated == nil)

        let rehearsal = try service.get(id: "AAAAAAAA-0000-4000-8000-000000000007").results.first
        let verifiedAtt = rehearsal?.attachments?.first { $0.filename == "stage-diagram.png" }
        let tamperedAtt = rehearsal?.attachments?.first { $0.filename == "tampered.png" }
        let hugeAtt = rehearsal?.attachments?.first { $0.filename == "huge.png" }
        #expect(verifiedAtt?.verified == true && verifiedAtt?.path == fixture.validAttachmentPath)
        #expect(tamperedAtt?.verified == false && tamperedAtt?.path == nil)
        #expect(hugeAtt?.verified == false && hugeAtt?.path == nil)

        let page1 = try service.list(options: .init(list: "Backlog"))
        #expect(page1.results.count == 25 && page1.outcome.nextCursor != nil)
        let page2 = try service.list(options: .init(list: "Backlog", cursor: page1.outcome.nextCursor))
        #expect(page2.results.count == 1 && page2.outcome.nextCursor == nil)
        #expect(try service.list(options: .init(list: "Backlog", limit: 500)).results.count == 26)
        #expect(throws: SmithError.self) { try service.list(options: .init(list: "Backlog", limit: 501)) }
        #expect(try service.list(options: .init(query: "cafe")).results.map(\.title).contains("Draft Café budget"))
        #expect(try service.sidebarGroups().results.first?.title == "Work")
        let studio = try service.sidebarLists().results.first { $0.title == "Studio Ops" }
        #expect(studio?.sections?.map(\.title) == ["Morning", "Deep Work"])
        #expect(try service.tags().results.map(\.name).sorted() == ["finance", "launch"])
        let smartSummary = try service.sidebarSmartLists().results
        #expect(smartSummary.count == 3 && smartSummary.allSatisfy { $0.filterEncoding == nil })
        let tplSummary = try service.sidebarTemplates().results
        #expect(tplSummary.first?.sectionCount == 2 && tplSummary.first?.sections?.isEmpty == false)
        #expect(try service.sharees(list: "Studio Ops").results.count == 2)
    }

    @Test("CobbleRemindersConfig allowlist and excludeLists scope visible lists and fail closed on blocked targets")
    func configAllowlistAndExcludeListsEnforced() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let scoped = RemindersReadService(
            storesDirectory: fixture.storesDir,
            config: CobbleRemindersConfig(
                defaultList: CobbleRemindersDefaultTarget(title: "Studio Ops"),
                lists: ["Studio Ops", "Backlog"],
                excludeLists: ["Archive"]
            ),
            timeZone: Self.utc,
            now: { Self.fixedNow },
            permissions: { (.granted, .granted) }
        )
        #expect(!((try scoped.sidebarLists().results.map(\.title)).contains("Archive")))
        #expect(throws: SmithError.self) { _ = try scoped.list(options: .init(list: "Archive")) }
    }

    private static func makeSQLiteService(fixture: RemindersSQLiteFixtureBuilder.FixturePaths) -> RemindersReadService {
        RemindersReadService(
            storesDirectory: fixture.storesDir, timeZone: utc, now: { fixedNow }, permissions: { (.granted, .granted) }
        )
    }
}
