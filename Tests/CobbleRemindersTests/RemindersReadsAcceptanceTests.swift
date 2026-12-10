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
        #expect(try service.lists().resolvedExitCode == .success)
        #expect(throws: SmithError.self) { _ = try service.deleted() }
    }

    @Test(arguments: [RemindersAccessStatus.granted, .notDetermined])
    func everySQLiteReadFailsClosedWithoutFullDiskAccess(access: RemindersAccessStatus) throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.denied, access) })
        let calls: [(String, () throws -> Void)] = [
            ("today", { _ = try service.today() }), ("tomorrow", { _ = try service.tomorrow() }),
            ("week", { _ = try service.week() }), ("upcoming", { _ = try service.upcoming(days: 30) }),
            ("overdue", { _ = try service.overdue() }), ("now", { _ = try service.nowWindow() }),
            ("due", { _ = try service.due(from: "2026-12-01", to: "2026-12-02") }),
            ("list", { _ = try service.list() }),
            ("get", { _ = try service.get(id: FakeRemindersStore.task) }),
            ("search", { _ = try service.search(query: "fixture") }), ("lists", { _ = try service.lists() }),
            ("groups", { _ = try service.groups() }), ("sections", { _ = try service.sections(list: "Studio Ops") }),
            ("export", { _ = try service.export() }),
            ("tags", { _ = try service.tags() }), ("smart-lists", { _ = try service.smartLists() }),
            ("templates", { _ = try service.templates() }), ("sharees", { _ = try service.sharees(list: "Studio Ops") })
        ]
        for (command, call) in calls {
            #expect(throws: SmithError.self, Comment(rawValue: command), performing: call).map { error in
                #expect(error.code == "full_disk_access_required" && error.exitCode == .permissionOrGuardBlocked)
                #expect(error.remediation?.contains("Full Disk Access") == true)
                #expect(error.remediation?.contains("System Settings") == true)
            }
        }
    }

    @Test("Date windows enforce overdue earlier-today, --before-today, now next-hour, week, upcoming, and due")
    func dateWindowsAndOverdueNowSemantics() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = Self.makeSQLiteService(fixture: fixture)

        let overdueDefault = try service.overdue().results.map(\.id)
        #expect(overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000001"))
        #expect(overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000002"))
        #expect(!overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000003"))
        #expect(!overdueDefault.contains("AAAAAAAA-0000-4000-8000-000000000004"))

        let overduePrior = try service.overdue(options: .init(beforeTodayOnly: true)).results.map(\.id)
        #expect(overduePrior == ["AAAAAAAA-0000-4000-8000-000000000001"])

        let nowIds = try service.nowWindow().results.map(\.id)
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000001"))
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000002"))
        #expect(nowIds.contains("AAAAAAAA-0000-4000-8000-000000000003"))
        #expect(!nowIds.contains("AAAAAAAA-0000-4000-8000-000000000004"))
        #expect(!nowIds.contains("AAAAAAAA-0000-4000-8000-000000000005"))

        let todayOut = try service.today().results
        let standaloneSubtask = todayOut.first { $0.id == "BBBBBBBB-0000-4000-8000-000000000003" }
        #expect(standaloneSubtask?.parentId == "AAAAAAAA-0000-4000-8000-000000000006")
        #expect(standaloneSubtask?.parentTitle == "Quarterly roadmap")

        #expect(try service.tomorrow().results.map(\.id) == ["AAAAAAAA-0000-4000-8000-000000000007"])
        let weekIds = try service.week().results.map(\.id)
        #expect(weekIds.contains("AAAAAAAA-0000-4000-8000-000000000008"))
        #expect(!weekIds.contains("AAAAAAAA-0000-4000-8000-000000000009"))
        #expect(try service.upcoming(days: 10).results.map(\.id).contains("AAAAAAAA-0000-4000-8000-000000000009"))
        #expect(try service.due(from: "2026-12-08", to: "2026-12-10").results.count == 1)
    }

    @Test("Inline notes truncation, inline Subtasks, 25-item pagination, SHA-512 attachments, and containers")
    func inlineNotesSubtasksPaginationAttachmentsAndContainers() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let service = Self.makeSQLiteService(fixture: fixture)

        let todayItems = try service.today().results
        let draftItem = todayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000003" }
        #expect((draftItem?.notes?.count ?? 0) <= 501 && draftItem?.notes?.hasSuffix("…") == true)
        #expect(draftItem?.notesTruncated == true)
        #expect(draftItem?.section?.title == "Morning" && draftItem?.tags == ["launch"])
        #expect(draftItem?.richLinks == nil && draftItem?.urgent == true)

        let lighting = todayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000004" }
        #expect(lighting?.subtasks == nil && lighting?.openSubtaskCount == 1)

        let fullTodayItems = try service.today(options: .init(view: .full)).results
        let fullDraft = fullTodayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000003" }
        #expect(fullDraft?.richLinks == ["https://example.com/spec"] && fullDraft?.notesTruncated == nil)
        let fullLighting = fullTodayItems.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000004" }
        #expect(fullLighting?.subtasks?.map(\.title) == ["Check dimmer pack"] && fullLighting?.openSubtaskCount == 1)

        let collapsed = try service.today(
            options: .init(includeNotes: false, includeSubtasks: false, view: .full)
        ).results
        #expect(collapsed.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000003" }?.notes == nil)
        #expect(collapsed.first { $0.id == "AAAAAAAA-0000-4000-8000-000000000004" }?.subtasks == nil)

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
        #expect(try service.list(options: .init(list: "Backlog", all: true)).results.count == 26)
        #expect(try service.search(query: "cafe").results.map(\.title).contains("Draft Café budget"))
        #expect(try service.groups().results.first?.title == "Work")
        #expect(try service.sections(list: "Studio Ops").results.map(\.title) == ["Morning", "Deep Work"])
        #expect(try service.tags().results.map(\.name).sorted() == ["finance", "launch"])
        let smartSummary = try service.smartLists().results
        #expect(smartSummary.count == 3 && smartSummary.allSatisfy { $0.filterEncoding == nil })
        let tplSummary = try service.templates().results
        #expect(tplSummary.first?.sectionCount == 2 && tplSummary.first?.sections == nil)
        #expect(try service.templates(view: .full).results.first?.sections?.isEmpty == false)
        #expect(try service.sharees(list: "Studio Ops").results.count == 2)
        let csvOut = try service.export(format: "csv", options: .init(list: "Backlog", view: .full)).csvText
        #expect(csvOut?.contains("Backlog task 26") == true)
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
        #expect(!((try scoped.lists().results.map(\.title)).contains("Archive")))
        #expect(throws: SmithError.self) { _ = try scoped.list(options: .init(list: "Archive")) }
    }

    private static func makeSQLiteService(fixture: RemindersSQLiteFixtureBuilder.FixturePaths) -> RemindersReadService {
        RemindersReadService(
            storesDirectory: fixture.storesDir, timeZone: utc, now: { fixedNow }, permissions: { (.granted, .granted) }
        )
    }
}
