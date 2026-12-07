import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

struct NotesCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "notes", abstract: "Read and write local Apple Notes.",
        subcommands: [NotesAccountsCommand.self, NotesFoldersCommand.self, NotesListCommand.self,
                      NotesGetCommand.self, NotesSearchCommand.self, NotesTagsCommand.self,
                      NotesAttachmentsCommand.self, NotesCreate.self, NotesUpdate.self, NotesMove.self,
                      NotesTrash.self, NotesFolder.self, NotesAppend.self, NotesPin.self, NotesUnpin.self,
                      NotesAttach.self, NotesChecklist.self, NotesTable.self, NotesTag.self, NotesLink.self,
                      NotesExportPDF.self, NotesShortcuts.self, NotesPrepareWrite.self, NotesReapSmoke.self])
}

extension NotesContentFeature: ExpressibleByArgument {}

extension CommandRoute {
    /// A passive Notes read, served only inside the Permission Host. Account scope is left to
    /// `NotesAccountResolver`, which treats aliases and account identifiers alike.
    static func notesRead(
        _ body: @escaping (NotesService, WarmHostInvocation) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        let descriptor = CobbleNotesDomain.descriptor
        var route = CommandRoute.host { _, environment, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
            let service = NotesService(NotesServiceConfiguration(
                config: host.context.config, scopeRule: host.context.scopeRule, environment: environment
            ))
            return try await body(service, host)
        }
        route.scopeLevel = "r"
        route.lane = { _ in .concurrent }
        route.scopeAccount = nil
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        return route
    }
}

/// Filters shared by `cobble notes list` and `cobble notes search`.
struct NotesPageOptions: ParsableArguments {
    @Option(help: "Notes Account alias or identifier.") var account: String?
    @Option(help: "Notes Folder identifier, path, or name.") var folder: String?
    @Flag(help: "Only pinned Notes.") var pinned = false
    @Option(help: "Only Notes modified after this ISO-8601 date or time.") var updatedAfter: String?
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

    var updatedAfterDate: Date? { updatedAfter.flatMap(Self.date) }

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
    @Option(help: "Notes Account alias or identifier.") var account: String?
    @Flag(help: "Include Recently Deleted and deleted folders.") var includeTrashed = false
    var route: CommandRoute {
        let (account, includeTrashed) = (account, includeTrashed)
        return .notesRead { service, _ in
            try SmithRenderer.renderList(service.folders(account: account, includeTrashed: includeTrashed))
        }
    }
}

struct NotesListCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List Notes, newest first.")
    static let defaultView: OutputView = .summary
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var page: NotesPageOptions
    @Flag(help: "Include Notes in Recently Deleted.") var includeTrashed = false
    var route: CommandRoute {
        let query = NotesListQuery(
            account: page.account, folder: page.folder, pinnedOnly: page.pinned, includeTrashed: includeTrashed,
            updatedAfter: page.updatedAfterDate, limit: page.limit, cursor: page.cursor,
            view: viewOptions.view ?? Self.defaultView
        )
        return .notesRead { service, _ in try SmithRenderer.renderList(service.list(query)) }
    }
}

struct NotesGetCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one Note.")
    static let defaultView: OutputView = .full
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier or x-coredata:// ID.") var id: String
    @Flag(help: "Fence the untrusted Note body and Embedded Transcript text.") var wrapUntrusted = false
    var route: CommandRoute {
        let (id, wrapUntrusted, view) = (id, wrapUntrusted, viewOptions.view ?? Self.defaultView)
        return .notesRead { service, _ in
            try SmithRenderer.renderList(service.get(id: id, view: view, wrapUntrusted: wrapUntrusted))
        }
    }
}

struct NotesSearchCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search Notes by title, snippet, body text, tag, or content.")
    static let defaultView: OutputView = .summary
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var page: NotesPageOptions
    @Argument(help: "Text to find in titles, snippets, and unlocked bodies.") var query: String?
    @Option(help: "Only Notes carrying this Note Tag.") var tag: String?
    @Flag(help: "Leave out Locked Notes.") var unlockedOnly = false
    @Option(help: "Only Notes with: checklists, tables, attachments, drawings, audio, or links.")
    var has: NotesContentFeature?
    var route: CommandRoute {
        let search = NotesSearchQuery(
            query: query, account: page.account, folder: page.folder, tag: tag, pinnedOnly: page.pinned,
            unlockedOnly: unlockedOnly, hasFeature: has, updatedAfter: page.updatedAfterDate, limit: page.limit,
            cursor: page.cursor, view: viewOptions.view ?? Self.defaultView
        )
        return .notesRead { service, _ in try SmithRenderer.renderList(service.search(search)) }
    }
}

struct NotesTagsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "tags", abstract: "List Note Tags in use.")
    @OptionGroup var options: CobbleOptions
    @Option(help: "Notes Account alias or identifier.") var account: String?
    var route: CommandRoute {
        let account = account
        return .notesRead { service, _ in try SmithRenderer.renderList(service.tags(account: account)) }
    }
}

struct NotesAttachmentsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attachments", abstract: "Inspect and export Note Attachments.",
        subcommands: [Inspect.self, Export.self])

    struct Inspect: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Inspect the attachments of one Note.")
        @OptionGroup var options: CobbleOptions
        @Argument(help: "Note identifier or x-coredata:// ID.") var noteId: String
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
        @Argument(help: "Note identifier or x-coredata:// ID.") var noteId: String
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
