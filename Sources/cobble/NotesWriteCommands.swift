import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

private func coordinator(_ host: WarmHostInvocation?, _ environment: any SystemEnvironment,
                         warmup: Bool = false) throws -> NotesWriteCoordinator {
    let descriptor = CobbleNotesDomain.descriptor
    guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
    return NotesWriteCoordinator(
        serviceConfiguration: .init(config: host.context.config, scopeRule: host.context.scopeRule,
                                    environment: environment),
        bridge: LiveNotesBridgeController(), launcher: LiveNotesAppLauncher(launchIfNeeded: warmup),
        executor: host.service(NotesSerialExecutor.self, of: descriptor) ?? NotesSerialExecutor()
    )
}

/// The transport acquires its lane before running the command. Prepare on a separate concurrent
/// request so a cold launch never consumes the serialized request's wait budget.
struct NotesPrepareWrite: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "prepare-write", shouldDisplay: false)
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute {
        var route = CommandRoute.host { _, environment, host in
            try await coordinator(host, environment, warmup: true).prepareForWrite()
            return PermissionHostOneShotResult(exitCode: 0)
        }
        route.scopeLevel = "rw"
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        return route
    }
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
        _ context: NotesWriteContext, dryRun: Bool,
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments },
        execute: @escaping (NotesWriteCoordinator) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        notesLaneWrite(context, dryRun: dryRun, forwarded: forwarded) { _, environment, host in
            try await execute(coordinator(host, environment))
        }
    }

    /// A command on the `notes` Write Lane. The caller validates and reads input files, warms Notes up on
    /// a concurrent request when `warmsUp`, and turns a lost receipt into an Uncertain Write.
    static func notesLaneWrite(
        _ context: NotesWriteContext, dryRun: Bool, scopeLevel: String = "rw", warmsUp: Bool = true,
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments }, body: @escaping Body
    ) -> CommandRoute {
        let descriptor = CobbleNotesDomain.descriptor
        var route = CommandRoute.write(to: descriptor, dryRun: dryRun, body)
        route.scopeLevel = scopeLevel
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        route.callerHandoff = { call in
            do {
                let arguments = try forwarded(call)
                if !dryRun, warmsUp {
                    let prepared = try await call.send(["notes", "prepare-write"], .concurrent)
                    guard prepared.exitCode == 0 else { return prepared }
                }
                let lane: CommandRoute.Lane = dryRun ? .concurrent : .writeLane(of: descriptor)
                do {
                    return try await call.send(arguments, lane)
                } catch let error as SmithError where error.code == "uncertain_write" && !dryRun {
                    return try context.uncertainPayload(error)
                } catch let error as POSIXError where error.code == .EPROTO && lane.isSerializedWrite {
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
    @Option(help: "Read HTML from a UTF-8 file.") var htmlFile: String?
    @Option(help: .hidden) var htmlBody: String?

    func validate() throws {
        let sources = [body, bodyFile, htmlFile, htmlBody].compactMap { $0 }
        guard sources.count <= 1 else { throw ValidationError("Supply only one body source.") }
        guard title != nil || !sources.isEmpty else { throw ValidationError("Supply a title or body.") }
        if let title, title.isEmpty || title.contains(where: \.isNewline) {
            throw ValidationError("Supply a nonempty, single-line title.")
        }
    }

    /// Only the caller opens input files. Forward their contents with canonical option names.
    func forwardFiles(_ arguments: [String], cwd: String) throws -> [String] {
        guard let file = bodyFile ?? htmlFile else { return arguments }
        let path = SmithPaths.resolvePath(file, relativeTo: cwd)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let flag = htmlFile == nil ? "--body" : "--html-body"
        return arguments + [flag + "=" + text] + (title.map { ["--title=" + $0] } ?? [])
    }

    func requireInlineBody() throws {
        if bodyFile != nil || htmlFile != nil {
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
    @Flag(help: "Preview this write.") var dryRun = false

    func validate() throws {
        if markdown, content.htmlFile != nil || content.htmlBody != nil {
            throw ValidationError("Supply Markdown as plain text, not HTML.")
        }
    }

    var route: CommandRoute {
        let context = NotesWriteContext(operation: "create", folder: folder, title: content.title)
        guard markdown else {
            return .notesWrite(context, dryRun: dryRun, forwarded: forwarded, execute: execute)
        }
        return .notesRich(context, dryRun: dryRun, forwarded: forwarded) { bridge, _ in
            try content.requireInlineBody()
            return try await renderPage(bridge.createMarkdown(.init(
                title: content.title, body: content.body, markdown: true, account: account, folder: folder,
                dryRun: dryRun
            )))
        }
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard content.bodyFile != nil || content.htmlFile != nil else { return call.arguments }
        var args = ["notes", "create"]
        if let view = viewOptions.view { args.append("--view=" + view.rawValue) }
        if let account { args.append("--account=" + account) }
        if let folder { args.append("--folder=" + folder) }
        if markdown { args.append("--markdown") }
        if dryRun { args.append("--dry-run") }
        return try content.forwardFiles(args, cwd: call.callerCwd)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try content.requireInlineBody()
        return try await renderPage(service.create(.init(title: content.title, body: content.body,
                                                         htmlBody: content.htmlBody, account: account,
                                                         folder: folder, dryRun: dryRun)))
    }
}

struct NotesUpdate: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "update", abstract: "Update a plain Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var content: NotesBodyOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false
    var route: CommandRoute {
        .notesWrite(.init(operation: "update", targetId: id, title: content.title),
                    dryRun: dryRun, forwarded: forwarded, execute: execute)
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard content.bodyFile != nil || content.htmlFile != nil else { return call.arguments }
        var args = ["notes", "update", id]
        if let view = viewOptions.view { args.append("--view=" + view.rawValue) }
        if let ifRevision { args.append("--if-revision=" + ifRevision) }
        if dryRun { args.append("--dry-run") }
        return try content.forwardFiles(args, cwd: call.callerCwd)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try content.requireInlineBody()
        return try await renderPage(service.update(.init(id: id, title: content.title, body: content.body,
                                                         htmlBody: content.htmlBody, ifRevision: ifRevision,
                                                         dryRun: dryRun)))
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
    @Flag(help: "Preview this write.") var dryRun = false
    var route: CommandRoute {
        .notesWrite(.init(operation: "move", targetId: id, folder: folder),
                    dryRun: dryRun, execute: execute)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try await renderPage(service.move(.init(id: id, folder: folder, account: account,
                                                ifRevision: ifRevision, dryRun: dryRun)))
    }
}

struct NotesTrash: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "trash", abstract: "Move a Note to Recently Deleted.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false
    var route: CommandRoute {
        .notesWrite(.init(operation: "trash", targetId: id),
                    dryRun: dryRun, execute: execute)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try await renderPage(service.trash(.init(id: id, ifRevision: ifRevision, dryRun: dryRun)))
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
        @Flag(help: "Preview this write.") var dryRun = false
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.create", folder: parent, title: name),
                        dryRun: dryRun, execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.createFolder(.init(name: name, account: account, parent: parent,
                                                            dryRun: dryRun)))
        }
    }

    struct Rename: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Rename a Notes Folder.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Folder identifier, name, or path.") var folder: String
        @Option(help: "New folder name.") var name: String
        @Option(help: "Account alias or identifier.") var account: String?
        @Flag(help: "Preview this write.") var dryRun = false
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.rename", folder: folder, title: name),
                        dryRun: dryRun, execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.renameFolder(.init(folder: folder, name: name, account: account,
                                                            dryRun: dryRun)))
        }
    }

    struct Trash: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Trash a Notes Folder.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Folder identifier, name, or path.") var folder: String
        @Option(help: "Account alias or identifier.") var account: String?
        @Flag(help: "Preview this write.") var dryRun = false
        var route: CommandRoute {
            .notesWrite(.init(operation: "folder.trash", folder: folder),
                        dryRun: dryRun, execute: execute)
        }

        func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
            try await renderPage(service.trashFolder(.init(folder: folder, account: account, dryRun: dryRun)))
        }
    }
}

struct NotesReapSmoke: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "reap-smoke", shouldDisplay: false)
    @OptionGroup var options: CobbleOptions
    var dryRun: Bool { false }
    var route: CommandRoute {
        .notesWrite(.init(operation: "reap-smoke", folder: SmithSmokePrefix.requiredPrefix),
                    dryRun: dryRun, execute: execute)
    }

    func execute(_ service: NotesWriteCoordinator) async throws -> PermissionHostOneShotResult {
        try await service.prepareForWrite()
        let ids = try await service.executor.runUncancelled {
            try NotesSmokeReaper().reapOrphanedSmokeFolders(serviceConfiguration: service.serviceConfiguration,
                                                           bridge: service.bridge)
        }
        return try renderPage(SmithPage(results: ids))
    }
}
