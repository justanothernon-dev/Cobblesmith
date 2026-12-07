import CobbleNotes
import Foundation
import SmithCore

extension NotesSchemaFixtures {
    static func exportPDFJSON() throws -> String {
        let page = SmithPage(results: [
            NotesPDFExportReceipt(
                id: "B1000000-0000-4000-8000-000000000001",
                account: "work",
                title: "Architecture Plan",
                path: "./architecture-plan.pdf",
                bytesWritten: 3_724
            )
        ])
        return String(bytes: try page.renderOutcomePage().stdout, encoding: .utf8) ?? ""
    }

    static func shortcutsStatusJSON() throws -> String {
        let report = NotesShortcutsStatusReport(
            installed: true,
            shortcutName: NotesShortcutsManifest.shortcutName,
            shortcutUUID: "928BFBAB-C9B0-4F94-A3F3-9D0FB8D0A7E5",
            workflowVersion: 1,
            installedAt: "2026-12-07T18:00:00Z",
            manifestValid: true,
            metadataPresent: true,
            availableActions: ["AppendToNoteLinkAction", "CreateNoteLinkAction", "PinNotesLinkAction"],
            missingRequirements: []
        )
        return String(bytes: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8) ?? ""
    }

    static func shortcutsInstallJSON() throws -> String {
        let receipt = NotesShortcutsInstallReceipt(
            installed: true,
            shortcutName: NotesShortcutsManifest.shortcutName,
            shortcutUUID: "928BFBAB-C9B0-4F94-A3F3-9D0FB8D0A7E5",
            workflowVersion: 1,
            installedAt: "2026-12-07T18:00:00Z",
            manifestPath: "/tmp/notes-shortcuts.json"
        )
        return String(bytes: try SmithRenderer.renderSingleton(receipt).stdout, encoding: .utf8) ?? ""
    }

    static func shortcutsUninstallJSON() throws -> String {
        let receipt = NotesShortcutsUninstallReceipt(
            removedManifest: true,
            shortcutName: NotesShortcutsManifest.shortcutName,
            shortcutUUID: "928BFBAB-C9B0-4F94-A3F3-9D0FB8D0A7E5",
            manualCleanupHint: "Remove Cobblesmith Notes Bridge in Shortcuts.app if no longer needed."
        )
        return String(bytes: try SmithRenderer.renderSingleton(receipt).stdout, encoding: .utf8) ?? ""
    }
}

extension SchemaContractTests {
    static var notesReadCases: [Case] {
        [
            Case(schema: ["notes", "accounts"]) { try NotesSchemaFixtures.accountsJSON() },
            Case(schema: ["notes", "folders"]) { try NotesSchemaFixtures.foldersJSON() },
            Case(schema: ["notes", "list"], view: .summary) { try NotesSchemaFixtures.listJSON(view: .summary) },
            Case(schema: ["notes", "list"], view: .full) { try NotesSchemaFixtures.listJSON(view: .full) },
            Case(schema: ["notes", "get"], view: .summary) { try NotesSchemaFixtures.getJSON(view: .summary) },
            Case(schema: ["notes", "get"]) { try NotesSchemaFixtures.getJSON(view: .full) },
            Case(schema: ["notes", "get"], view: .full) { try NotesSchemaFixtures.getJSON(view: .full) },
            Case(schema: ["notes", "search"], view: .summary) { try NotesSchemaFixtures.searchJSON(view: .summary) },
            Case(schema: ["notes", "search"], view: .full) { try NotesSchemaFixtures.searchJSON(view: .full) },
            Case(schema: ["notes", "tags"]) { try NotesSchemaFixtures.tagsJSON() },
            Case(schema: ["notes", "attachments", "inspect"]) { try NotesSchemaFixtures.attachmentsInspectJSON() },
            Case(schema: ["notes", "attachments", "export"]) { try NotesSchemaFixtures.attachmentsExportJSON() }
        ]
    }

    static var notesWriteCases: [Case] {
        [
            Case(schema: ["notes", "create"]) { try NotesSchemaFixtures.writeReceiptJSON(action: "create") },
            Case(schema: ["notes", "create"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "create", dryRun: true)
            },
            Case(schema: ["notes", "update"]) { try NotesSchemaFixtures.writeReceiptJSON(action: "update") },
            Case(schema: ["notes", "move"]) { try NotesSchemaFixtures.writeReceiptJSON(action: "move") },
            Case(schema: ["notes", "trash"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "trash", trashed: true)
            },
            Case(schema: ["notes", "folder", "create"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "folder.create", isFolder: true)
            },
            Case(schema: ["notes", "folder", "rename"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "folder.rename", isFolder: true)
            },
            Case(schema: ["notes", "folder", "trash"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "folder.trash", isFolder: true, trashed: true)
            }
        ]
    }

    static var notesRichCases: [Case] {
        [
            Case(schema: ["notes", "create"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "create", engine: "shortcuts")
            },
            Case(schema: ["notes", "append"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "append", engine: "shortcuts")
            },
            Case(schema: ["notes", "append"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "append", dryRun: true)
            },
            Case(schema: ["notes", "pin"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "pin", engine: "shortcuts")
            },
            Case(schema: ["notes", "unpin"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "unpin", engine: "shortcuts")
            },
            Case(schema: ["notes", "attach"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "attach", engine: "shortcuts")
            },
            Case(schema: ["notes", "checklist"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "checklist", engine: "shortcuts")
            },
            Case(schema: ["notes", "table", "create"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "table.create", engine: "shortcuts")
            },
            Case(schema: ["notes", "tag", "add"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "tag.add", engine: "shortcuts")
            },
            Case(schema: ["notes", "tag", "remove"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "tag.remove", engine: "shortcuts")
            },
            Case(schema: ["notes", "link", "add"]) {
                try NotesSchemaFixtures.writeReceiptJSON(action: "link.add", engine: "shortcuts")
            },
            Case(schema: ["notes", "export-pdf"]) { try NotesSchemaFixtures.exportPDFJSON() },
            Case(schema: ["notes", "shortcuts", "status"]) { try NotesSchemaFixtures.shortcutsStatusJSON() },
            Case(schema: ["notes", "shortcuts", "install"]) { try NotesSchemaFixtures.shortcutsInstallJSON() },
            Case(schema: ["notes", "shortcuts", "uninstall"]) { try NotesSchemaFixtures.shortcutsUninstallJSON() }
        ]
    }
}
