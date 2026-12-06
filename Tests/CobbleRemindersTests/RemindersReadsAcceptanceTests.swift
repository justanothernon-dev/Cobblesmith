import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders SQLite Reads, Windows, and Permission Matrix Acceptance")
struct RemindersReadsAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("2x2 Permission Matrix part 1: FDA-only SQLite reads succeed passively without touching EventKit or REMStore")
    func permissionMatrixFDAOnlyPassiveSQLiteReads() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }

        let fallback = CountingFallbackReader()
        let deleted = CountingDeletedReader()
        let fdaOnly = RemindersReadService(
            storesDirectory: fixture.storesDir,
            timeZone: Self.utc,
            now: { Self.fixedNow },
            permissions: { (.granted, .denied) },
            fallbackReader: fallback,
            deletedReader: deleted
        )
        let listsOut = try fdaOnly.lists()
        #expect(listsOut.resolvedExitCode == .success)
        #expect(listsOut.extras.fidelity == nil && listsOut.outcome.warnings == nil)
        #expect(fallback.callCount == 0 && deleted.callCount == 0)
        #expect(throws: SmithError.self) { _ = try fdaOnly.deleted() }
    }

    @Test("2x2 Permission Matrix part 2: EventKit limited fallback without FDA and fail-closed SQLite-only reads")
    func permissionMatrixEventKitFallbackAndFailClosed() throws {
        let missingDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fallback = CountingFallbackReader()
        let deleted = CountingDeletedReader()
        let ekOnly = RemindersReadService(
            storesDirectory: missingDir,
            timeZone: Self.utc,
            now: { Self.fixedNow },
            permissions: { (.denied, .granted) },
            fallbackReader: fallback,
            deletedReader: deleted
        )
        let degraded = try ekOnly.today()
        #expect(degraded.resolvedExitCode == .success)
        #expect(degraded.extras.fidelity == .eventKitLimited && degraded.outcome.warnings?.isEmpty == false)
        #expect(fallback.callCount > 0)
        #expect(try ekOnly.deleted().results.count == 1)

        for action in [
            { _ = try ekOnly.groups() }, { _ = try ekOnly.sections(list: "Studio Ops") },
            { _ = try ekOnly.tags() }, { _ = try ekOnly.smartLists() },
            { _ = try ekOnly.templates() }, { _ = try ekOnly.sharees(list: "Studio Ops") }
        ] {
            #expect(throws: SmithError.self) { try action() }
        }

        let neither = RemindersReadService(
            storesDirectory: missingDir, timeZone: Self.utc, now: { Self.fixedNow },
            permissions: { (.denied, .notDetermined) }, fallbackReader: fallback, deletedReader: deleted
        )
        do {
            _ = try neither.today()
            Issue.record("Expected exit 4 when both FDA and Reminders access are absent")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.remediation?.contains("cobble authorize") == true)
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

final class CountingFallbackReader: RemindersEventKitFallbackReading, @unchecked Sendable {
    var callCount = 0
    func fetchLists() throws -> [ReminderListRecord] {
        callCount += 1
        return [ReminderListRecord(id: "11111111-1111-4111-8111-111111111111", title: "Studio Ops")]
    }
    func fetchReminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        callCount += 1
        return [ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000003", title: "Send draft before 3pm",
            listId: "11111111-1111-4111-8111-111111111111", listTitle: "Studio Ops", dueDate: "2026-12-01T14:45:00Z"
        )]
    }
}

final class CountingDeletedReader: RemindersDeletedReading, @unchecked Sendable {
    var callCount = 0
    func fetchDeletedReminders() throws -> [DeletedReminderRecord] {
        callCount += 1
        return [DeletedReminderRecord(id: "99999999-9999-4999-8999-999999999999", title: "Trashed item")]
    }
}
