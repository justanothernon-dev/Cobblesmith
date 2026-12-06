import Foundation
import SQLite3
import Testing

@testable import CobbleReminders

@Suite("Reminder attachment, date and preview edge cases")
struct RemindersReadAndPreviewEdgeTests {
    @Test func explicitOffsetsKeepBothOccurrencesOfRepeatedHour() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let first = try RemindersDateParser.parse("2026-11-01T01:30:00-04:00", timeZone: zone)
        let second = try RemindersDateParser.parse("2026-11-01T01:30:00-05:00", timeZone: zone)
        #expect(second.date.timeIntervalSince(first.date) == 3_600)
        #expect(second.formatted == "2026-11-01T01:30:00-05:00")
        #expect(second.components.date == second.date)
        let store = LiveEventKitRemindersStore()
        #expect(store.matchesDate(second, actual: second.components))
        #expect(!store.matchesDate(second, actual: first.components))
    }

    @Test func legacyAttachmentsPassThroughDigestVerification() throws {
        let fixture = try RemindersSQLiteFixtureBuilder.build()
        defer { try? FileManager.default.removeItem(at: fixture.rootDir) }
        let path = fixture.storesDir.appendingPathComponent("Data-account1.sqlite").path
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        try #require(status == SQLITE_OK)
        RemindersSQLiteFixtureBuilder.exec(try #require(connection), """
        CREATE TABLE ZREMCDSAVEDATTACHMENT AS
          SELECT ZREMINDER2 AS ZREMINDER, ZFILENAME, ZUTI, ZSHA512SUM, 'image' AS ZATTACHMENTTYPERAWVALUE,
                 ZMARKEDFORDELETION FROM ZREMCDOBJECT WHERE Z_PK IN (220, 221, 222);
        DELETE FROM ZREMCDOBJECT WHERE Z_PK IN (220, 221, 222);
        UPDATE ZREMCDSAVEDATTACHMENT SET ZMARKEDFORDELETION = 1 WHERE ZFILENAME = 'huge.png';
        """)
        let service = RemindersReadService(storesDirectory: fixture.storesDir, permissions: { (.granted, .denied) })
        let item = try #require(try service.get(id: "AAAAAAAA-0000-4000-8000-000000000007").results.first)
        let attachments = item.attachments ?? []
        #expect(attachments.count == 2)
        let valid = try #require(attachments.first { $0.filename == "stage-diagram.png" })
        #expect(valid.verified && valid.path == fixture.validAttachmentPath && valid.kind == "image")
        let tampered = try #require(attachments.first { $0.filename == "tampered.png" })
        #expect(!tampered.verified && tampered.path == nil)
    }

    @Test func attachmentResolverCreditsTheAdaptation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("Sources/CobbleReminders/Reads/RemindersAttachmentResolver.swift")
        let header = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").prefix(8)
        #expect(header.contains("// Copyright (c) 2026 RemCTL contributors."))
    }

    @Test func sectionPreviewIncludesSiblingOrder() async throws {
        let privateStore = SplitIdentityPrivateStore()
        privateStore.extraSections = [.init(id: "SEC-2", title: "Afternoon")]
        let service = RemindersWriteService(publicStore: FakePublicRemindersStore(), privateStore: privateStore)
        let preview = try await service.reorderSection(target: "Morning", list: "Errands",
                                                       placement: .init(last: true), dryRun: true)
        let receipt = try #require(preview.results.first)
        #expect(receipt.orderedIds == ["SEC-2", "SEC-1"])
        #expect(receipt.changes == [.init(field: "orderedIds", before: "SEC-1, SEC-2", after: "SEC-2, SEC-1")])
    }

    @Test func groupPreviewIncludesRequestedOrderAndTitle() async throws {
        let store = FakePublicRemindersStore()
        store.storedLists = [.init(id: "L-1", title: "Tasks"), .init(id: "L-2", title: "Ideas")]
        let privateStore = SplitIdentityPrivateStore()
        privateStore.extraGroups = [.init(id: "G-2", title: "Projects", childListIds: ["L-1", "L-2"])]
        let service = RemindersWriteService(publicStore: store, privateStore: privateStore)
        let preview = try await service.updateGroup(target: "Projects", newTitle: "Queue",
                                                    orderedLists: ["Ideas", "Tasks"], dryRun: true)
        let receipt = try #require(preview.results.first)
        #expect(receipt.changes?.contains(.init(field: "childListIds", before: "L-1, L-2", after: "L-2, L-1")) == true)
        #expect(receipt.changes?.contains(.init(field: "title", before: "Projects", after: "Queue")) == true)
        #expect(receipt.orderedIds == ["L-2", "L-1"])
    }
}
