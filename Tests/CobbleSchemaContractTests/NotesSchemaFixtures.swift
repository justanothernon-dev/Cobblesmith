import CobbleNotes
import Foundation
import SmithCore
import SmithVision

/// Invented Apple Notes pages rendered through `SmithRenderer` for schema validation.
enum NotesSchemaFixtures {
    private static let workAcctUUID = "A1000000-0000-4000-8000-000000000001"
    private static let folderUUID = "F1000000-0000-4000-8000-000000000001"
    private static let noteUUID = "B1000000-0000-4000-8000-000000000001"
    private static let targetUUID = "B2000000-0000-4000-8000-000000000002"
    private static let tableAttUUID = "C1000000-0000-4000-8000-000000000001"
    private static let audioAttUUID = "C2000000-0000-4000-8000-000000000002"
    private static let scanAttUUID = "C3000000-0000-4000-8000-000000000003"
    private static let storeUUID = "99000000-0000-4000-8000-000000000099"

    static func accountsJSON() throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(total: 1),
            results: [NotesAccountItem(
                account: "work",
                accountId: workAcctUUID,
                accountName: "iCloud",
                accountType: "icloud",
                noteCount: 12,
                folderCount: 3
            )]
        )
        return try render(page)
    }

    static func foldersJSON() throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(total: 2),
            results: [
                NotesFolderItem(
                    id: folderUUID,
                    account: "work",
                    name: "Sprint Notes",
                    path: "Sprint Notes",
                    kind: "folder",
                    noteCount: 4
                ),
                NotesFolderItem(
                    id: "F2000000-0000-4000-8000-000000000002",
                    account: "work",
                    name: "Tagged",
                    path: "Tagged",
                    parentId: folderUUID,
                    kind: "smart",
                    noteCount: 0
                )
            ]
        )
        return try render(page)
    }

    static func noteItem(view: OutputView, readsBody: Bool) -> NoteReadItem {
        var item = NoteReadItem(
            id: noteUUID,
            account: "work",
            folderId: folderUUID,
            folderPath: "Sprint Notes",
            title: "Architecture Plan",
            snippet: "Passive SQLite reads and WAL safety",
            createdAt: "2026-12-07T14:00:00Z",
            modifiedAt: "2026-12-07T15:00:00Z",
            revision: "1:2:1:0x41c77d0a00000000"
        )
        item.pinned = true
        item.hasChecklist = true
        item.hasTable = true
        item.hasAttachments = true
        if view == .full {
            item.coreDataId = "x-coredata://\(storeUUID)/ICNote/p101"
            if readsBody {
                populateFullBody(&item)
            }
        }
        return item
    }

    private static func populateFullBody(_ item: inout NoteReadItem) {
        item.markdown = "# Architecture Plan\n- [x] Passive reads #launch"
        item.plainText = "Architecture Plan\nPassive reads #launch"
        item.checklists = [
            NotesChecklistItem(
                id: "11111111-1111-4111-8111-111111111111",
                text: "Passive reads",
                checked: true,
                indent: 1
            )
        ]
        item.tables = [NotesTableItem(attachmentId: tableAttUUID, rows: [["Stage", "Status"], ["Slice 2", "Ready"]])]
        item.tags = ["launch"]
        item.links = [
            NotesLinkItem(
                kind: "note",
                url: "applenotes://showNote?identifier=\(targetUUID)",
                text: "Related Spec",
                targetNoteId: targetUUID,
                status: "found"
            )
        ]
        item.attachments = [
            NotesAttachmentSummary(
                id: scanAttUUID,
                typeUti: "com.apple.notes.gallery",
                title: "Receipt Scan",
                filename: "receipt.png",
                localAvailable: true,
                byteSize: 4_096,
                ocrSummary: "Total 54.00"
            )
        ]
        item.embeddedTranscripts = [
            NotesEmbeddedTranscript(
                attachmentId: audioAttUUID,
                source: "apple_notes",
                text: "Ready to ship.",
                summary: "Status note",
                segments: [
                    NotesEmbeddedTranscriptSegment(
                        text: "Ready to ship.",
                        start: 0.2,
                        duration: 0.9,
                        speaker: "Speaker 1"
                    )
                ]
            )
        ]
    }

    static func listJSON(view: OutputView) throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(nextCursor: "cursor-1"),
            results: [noteItem(view: view, readsBody: false)]
        )
        return try render(page)
    }

    static func getJSON(view: OutputView) throws -> String {
        let page = SmithPage(results: [noteItem(view: view, readsBody: true)])
        return try render(page)
    }

    static func searchJSON(view: OutputView) throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(warnings: ["Reached metadata scan limit (2000)."]),
            extras: NotesSearchOutcomeExtras(stoppedEarly: true, scannedCount: 2_000, unreadableCount: 1),
            results: [noteItem(view: view, readsBody: false)]
        )
        return try render(page)
    }

    static func tagsJSON() throws -> String {
        let page = SmithPage(
            outcome: SmithOutcome(total: 1),
            results: [NotesTagItem(tag: "launch", noteCount: 2, accounts: ["work"])]
        )
        return try render(page)
    }

    static func attachmentsInspectJSON() throws -> String {
        let recognized = SmithRecognizedDocument(
            text: "Total 54.00",
            paragraphs: ["Total 54.00"],
            tables: [
                SmithRecognizedTable(
                    rows: [[
                        SmithRecognizedTableCell(rowRange: 0...0, columnRange: 0...0, text: "Total"),
                        SmithRecognizedTableCell(rowRange: 0...0, columnRange: 1...1, text: "54.00")
                    ]],
                    rowCount: 1,
                    columnCount: 2
                )
            ],
            lists: [SmithRecognizedList(items: ["Item 1"])],
            barcodes: [SmithRecognizedBarcode(symbology: "VNBarcodeSymbologyQR", payload: "QR-42")]
        )
        let page = SmithPage(results: [
            NotesAttachmentInspectItem(
                id: scanAttUUID,
                noteId: noteUUID,
                account: "work",
                typeUti: "com.apple.notes.gallery",
                title: "Receipt Scan",
                filename: "receipt.png",
                localAvailable: true,
                byteSize: 4_096,
                ocrSummary: "Total 54.00",
                extractedDocument: recognized
            )
        ])
        return try render(page)
    }

    static func attachmentsExportJSON() throws -> String {
        let page = SmithPage(results: [
            NotesAttachmentExportItem(
                id: scanAttUUID,
                noteId: noteUUID,
                account: "work",
                typeUti: "com.apple.notes.gallery",
                path: "./receipt.png",
                bytesWritten: 4_096
            )
        ])
        return try render(page)
    }

    static func writeReceiptJSON(
        action: String,
        isFolder: Bool = false,
        trashed: Bool = false,
        dryRun: Bool = false,
        engine: String = "scriptingBridge"
    ) throws -> String {
        let receipt = NotesWriteReceipt(
            id: isFolder ? folderUUID : noteUUID,
            coreDataId: dryRun ? nil : "x-coredata://\(storeUUID)/\(isFolder ? "ICFolder" : "ICNote")/p101",
            account: "work",
            folderId: isFolder ? nil : folderUUID,
            folderPath: "Sprint Notes",
            title: isFolder ? nil : "Architecture Plan",
            name: isFolder ? "Sprint Notes" : nil,
            revision: isFolder || dryRun ? nil : "2:3:1:0x41c77d0a00000000",
            action: action,
            engine: dryRun ? "dryRun" : engine,
            elapsedMs: dryRun ? nil : 24,
            readbackAttempts: dryRun ? nil : 1,
            trashed: trashed
        )
        let page = SmithPage(outcome: SmithOutcome(dryRun: dryRun), results: [receipt])
        return try render(page)
    }

    private static func render<Page: SmithRenderablePage>(_ page: Page) throws -> String {
        String(bytes: try page.renderOutcomePage().stdout, encoding: .utf8) ?? ""
    }
}
