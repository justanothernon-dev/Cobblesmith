import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

private func coordinator(
    _ host: WarmHostInvocation?, _ environment: any SystemEnvironment
) throws -> NotesWriteCoordinator {
    let descriptor = CobbleNotesDomain.descriptor
    guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
    return NotesWriteCoordinator(
        serviceConfiguration: .init(config: host.context.config, scopeRule: host.context.scopeRule,
                                    environment: environment)
    )
}

struct NotesWriteContext: Encodable {
    var operation: String
    var targetId: String?
    var folder: String?
    var title: String?

    func uncertain(_ detail: String) throws -> PermissionHostOneShotResult {
        try uncertainPayload(NotesErrors.uncertain("\(operation), \(detail)"))
    }

    func uncertainPayload(_ error: SmithError) throws -> PermissionHostOneShotResult {
        struct Failure: Encodable {
            let error: SmithErrorPayload
            let context: NotesWriteContext
        }
        let payload = error.payload.withBuildInfo(version: SmithCore.version, commit: SmithCore.buildCommit)
        let failure = Failure(error: payload, context: self)
        return try SmithRenderer.renderSingleton(failure, exitCode: error.exitCode)
    }
}

extension CommandRoute {
    fileprivate static func notesWrite(
        _ context: NotesWriteContext,
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments },
        execute: @escaping (NotesWriteCoordinator) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        notesLaneWrite(context, forwarded: forwarded) { _, environment, host in
            try await execute(coordinator(host, environment))
        }
    }

    /// A command on the `notes` Write Lane. The caller reads input files and turns a lost
    /// receipt into an Uncertain Write.
    static func notesLaneWrite(
        _ context: NotesWriteContext, scopeLevel: String = "rw",
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments }, body: @escaping Body
    ) -> CommandRoute {
        let descriptor = CobbleNotesDomain.descriptor
        var route = CommandRoute.write(to: descriptor, dryRun: false, body)
        route.scopeLevel = scopeLevel
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        route.callerHandoff = { call in
            do {
                let arguments = try forwarded(call)
                do {
                    return try await call.send(arguments, .writeLane(of: descriptor))
                } catch let error as SmithError where error.code == "uncertain_write" {
                    return try context.uncertainPayload(error)
                } catch let error as POSIXError where error.code == .EPROTO {
                    return try context.uncertain("Invalid Permission Host receipt")
                }
            } catch { return SmithRenderer.renderError(error) }
        }
        return route
    }
}

struct NotesBodyOptions: ParsableArguments {
    @Option(help: "Title on the first line.") var title: String?
    @Option(help: "Plain text content.") var body: String?
    @Option(help: "Read plain text from a UTF-8 file.") var bodyFile: String?

    func validate() throws {
        let sources = [body, bodyFile].compactMap { $0 }
        guard sources.count <= 1 else { throw ValidationError("Supply only one body source.") }
        guard title != nil || !sources.isEmpty else { throw ValidationError("Supply a title or body.") }
        if let title, title.isEmpty || title.contains(where: \.isNewline) {
            throw ValidationError("Supply a nonempty, single-line title.")
        }
    }

    /// Only the caller opens input files. Forward their contents with canonical option names.
    func forwardFiles(_ arguments: [String], cwd: String) throws -> [String] {
        guard let file = bodyFile else { return arguments }
        let path = SmithPaths.resolvePath(file, relativeTo: cwd)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        return arguments + ["--body=" + text] + (title.map { ["--title=" + $0] } ?? [])
    }

    func requireInlineBody() throws {
        if bodyFile != nil {
            throw SmithError(code: "invalid_body_source", message: "The caller must read input files.",
                             exitCode: .usageError)
        }
    }
}

struct NotesCreate: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var content: NotesBodyOptions
    @Option(help: "Account alias or identifier.") var account: String?
    @Option(help: "Destination folder identifier, name, or path.") var folder: String?
    @Flag(help: "Interpret body as Markdown via the opt-in Shortcuts bridge.") var markdown = false

    var route: CommandRoute {
        let context = NotesWriteContext(operation: "create", folder: folder, title: content.title)
        guard markdown else {
            return .notesWrite(context, forwarded: forwarded, execute: execute)
        }
        return .notesRich(context, forwarded: forwarded) { bridge, _ in
            try content.requireInlineBody()
            return try await renderPage(bridge.createMarkdown(
                title: content.title, body: content.body, folder: folder, account: account
            ))
        }
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard content.bodyFile != nil else { return call.arguments }
        var args = ["notes", "create"]
        if let view = viewOptions.view { args.append("--view=" + view.rawValue) }
        if let account { args.append("--account=" + account) }
        if let folder { args.append("--folder=" + folder) }
        if markdown { args.append("--markdown") }
        return try content.forwardFiles(args, cwd: call.callerCwd)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try content.requireInlineBody()
        return try await renderPage(
            service.create(title: content.title, body: content.body, folder: folder, account: account)
        )
    }
}

struct NotesUpdate: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "Update a plain Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var content: NotesBodyOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Expected Note revision.") var ifRevision: String?
    var route: CommandRoute {
        .notesWrite(.init(operation: "update", targetId: id, title: content.title),
                    forwarded: forwarded, execute: execute)
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard content.bodyFile != nil else { return call.arguments }
        var args = ["notes", "update", id]
        if let view = viewOptions.view { args.append("--view=" + view.rawValue) }
        if let ifRevision { args.append("--if-revision=" + ifRevision) }
        return try content.forwardFiles(args, cwd: call.callerCwd)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try content.requireInlineBody()
        return try await renderPage(
            service.update(id: id, title: content.title, body: content.body, ifRevision: ifRevision)
        )
    }
}

struct NotesMove: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "move", abstract: "Move a Note to a folder.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Destination folder identifier, name, or path.") var folder: String
    @Option(help: "Account alias or identifier.") var account: String?
    @Option(help: "Expected Note revision.") var ifRevision: String?
    var route: CommandRoute {
        .notesWrite(.init(operation: "move", targetId: id, folder: folder),
                    execute: execute)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try await renderPage(service.move(id: id, folder: folder, account: account, ifRevision: ifRevision))
    }
}

struct NotesTrash: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "trash", abstract: "Move a Note to Recently Deleted.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Expected Note revision.") var ifRevision: String?
    var route: CommandRoute {
        .notesWrite(.init(operation: "trash", targetId: id),
                    execute: execute)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try await renderPage(service.trash(id: id, ifRevision: ifRevision))
    }
}

struct NotesFolder: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "folder", abstract: "Manage Notes Folders.",
                                                    subcommands: [Create.self, Rename.self, Trash.self])

    struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Create a Notes Folder.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Option(help: "Folder name.") var name: String
        @Option(help: "Account alias or identifier.") var account: String?
        @Option(help: "Parent folder identifier, name, or path.") var parent: String?
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.create", folder: parent, title: name),
                        execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.createFolder(name: name, parent: parent, account: account))
        }
    }

    struct Rename: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Rename a Notes Folder.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Folder identifier, name, or path.") var folder: String
        @Option(help: "New folder name.") var name: String
        @Option(help: "Account alias or identifier.") var account: String?
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.rename", folder: folder, title: name),
                        execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.renameFolder(target: folder, name: name, account: account))
        }
    }

    struct Trash: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Trash a Notes Folder.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Folder identifier, name, or path.") var folder: String
        @Option(help: "Account alias or identifier.") var account: String?
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.trash", folder: folder),
                        execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.trashFolder(target: folder, account: account))
        }
    }
}
