import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

struct NotesCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "notes", abstract: "Read and write local Apple Notes.",
        subcommands: [NotesAccountsCommand.self, NotesFoldersCommand.self, NotesTagsCommand.self,
                      NotesListCommand.self, NotesGetCommand.self, NotesCreate.self, NotesUpdate.self,
                      NotesAppend.self, NotesMove.self, NotesTrash.self, NotesPin.self, NotesTag.self,
                      NotesChecklist.self, NotesExportPDF.self, NotesAttachmentCommand.self, NotesFolder.self,
                      NotesShortcuts.self])
}

extension NotesContentFeature: ExpressibleByArgument {}

extension CommandRoute {
    /// A passive Notes read, served only inside the Permission Host.
    static func notesRead(
        _ body: @escaping (NotesService, WarmHostInvocation) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        let descriptor = CobbleNotesDomain.descriptor
        var route = CommandRoute.host(domain: descriptor) { _, environment, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
            let service = NotesService(NotesServiceConfiguration(
                config: host.context.config, environment: environment
            ))
            return try await body(service, host)
        }
        route.lane = { _ in .concurrent }
        return route
    }
}

struct NotesAccountsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "accounts", abstract: "List permitted Notes Accounts.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        .notesRead { service, _ in try SmithRenderer.renderList(service.accounts()) }
    }
}

struct NotesFoldersCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "folders", abstract: "List Notes Folders and Smart Folders.")
    @OptionGroup var options: CobbleOptions
    @Option(help: "Notes Account alias, name, or identifier.") var account: String?
    @Flag(help: "Include Recently Deleted and deleted folders.") var includeTrashed = false
    var route: CommandRoute {
        let (account, includeTrashed) = (account, includeTrashed)
        return .notesRead { service, _ in
            try SmithRenderer.renderList(service.folders(account: account, includeTrashed: includeTrashed))
        }
    }
}

struct NotesListCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "list", abstract: "List or search Notes, newest first.")
    @OptionGroup var options: CobbleOptions
    @Option(help: "Text to find in titles, snippets, and unlocked bodies.") var query: String?
    @Option(help: "Notes Account alias, name, or identifier.") var account: String?
    @Option(help: "Notes Folder identifier, path, or name.") var folder: String?
    @Option(help: "Only Notes carrying this Note Tag.") var tag: String?
    @Flag(help: "Only pinned Notes.") var pinned = false
    @Flag(help: "Leave out Locked Notes.") var unlockedOnly = false
    @Option(help: "Only Notes with: checklists, tables, attachments, drawings, audio, or links.")
    var has: NotesContentFeature?
    @Option(help: "Only Notes modified after this ISO-8601 date or time.") var updatedAfter: String?
    @Flag(help: "Include Notes in Recently Deleted.") var includeTrashed = false
    @Option(help: "Maximum Notes to return (default: \(NotesListQuery.defaultLimit), max: \(NotesListQuery.maxLimit)).")
    var limit = NotesListQuery.defaultLimit
    @Option(help: "nextCursor from the previous page.") var cursor: String?

    func validate() throws {
        guard (1...NotesListQuery.maxLimit).contains(limit) else {
            throw ValidationError("Pass --limit between 1 and \(NotesListQuery.maxLimit).")
        }
        if let updatedAfter, Self.date(updatedAfter) == nil {
            throw ValidationError("Pass --updated-after as an ISO-8601 date or time, such as 2026-12-07T09:00:00Z.")
        }
    }

    var route: CommandRoute {
        let query = NotesListQuery(
            query: query, account: account, folder: folder, tag: tag, pinnedOnly: pinned,
            unlockedOnly: unlockedOnly, hasFeature: has, updatedAfter: updatedAfter.flatMap(Self.date),
            includeTrashed: includeTrashed, limit: limit, cursor: cursor
        )
        return .notesRead { service, _ in try SmithRenderer.renderList(service.list(query)) }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [
            [.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]
        ] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

struct NotesGetCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one Note.")
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Note identifier.") var id: String
    @Flag(help: "Fence the Note body, Checklist Item text, table cells, Note Link labels, and transcript segments.")
    var wrapUntrusted = false
    var route: CommandRoute {
        let (id, wrapUntrusted) = (id, wrapUntrusted)
        return .notesRead { service, _ in
            try SmithRenderer.renderList(service.get(id: id, wrapUntrusted: wrapUntrusted))
        }
    }
}

struct NotesTagsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "tags", abstract: "List Note Tags in use.")
    @OptionGroup var options: CobbleOptions
    @Option(help: "Notes Account alias, name, or identifier.") var account: String?
    var route: CommandRoute {
        let account = account
        return .notesRead { service, _ in try SmithRenderer.renderList(service.tags(account: account)) }
    }
}

struct NotesAttachmentCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attachment", abstract: "Inspect, export, and add Note Attachments.",
        subcommands: [Inspect.self, Export.self, NotesAttachmentAdd.self])

    struct Inspect: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Inspect the attachments of one Note.")
        @OptionGroup var options: CobbleOptions
        @Argument(help: "Note identifier.") var noteId: String
        @Option(help: "Only this attachment.") var attachment: String?
        @Flag(help: "Recognize text, tables, lists, and barcodes in the local file.") var extractDocument = false
        var route: CommandRoute {
            let (noteId, attachment, extractDocument) = (noteId, attachment, extractDocument)
            return .notesRead { service, _ in
                try SmithRenderer.renderList(await service.inspectAttachments(
                    noteId: noteId, attachmentId: attachment, extractDocument: extractDocument
                ))
            }
        }
    }

    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Copy downloaded attachments out of Notes.")
        @OptionGroup var options: CobbleOptions
        @Argument(help: "Note identifier.") var noteId: String
        @Option(help: "Only this attachment.") var attachment: String?
        @Option(help: "Output file path for one attachment.") var out: String?
        @Option(help: "Output directory for every downloaded attachment.") var outDir: String?
        @Flag(help: "Replace existing files.") var overwrite = false

        func validate() throws {
            guard (out == nil) != (outDir == nil) else {
                throw ValidationError("Pass exactly one of --out or --out-dir.")
            }
        }

        var route: CommandRoute {
            let command = self
            return .notesRead { service, host in
                try SmithRenderer.renderList(service.exportAttachments(NotesAttachmentExportRequest(
                    noteId: command.noteId, attachmentId: command.attachment,
                    outputFilePath: command.out.map { WarmHostInvocation.resolvePath($0, host: host) },
                    outputDirectoryPath: command.outDir.map { WarmHostInvocation.resolvePath($0, host: host) },
                    overwrite: command.overwrite
                )))
            }
        }
    }
}
