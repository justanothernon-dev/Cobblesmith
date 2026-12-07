import ArgumentParser
import CobbleNotes
import Darwin
import Foundation
import SmithCore

extension NotesChecklistStateChange: ExpressibleByArgument {}

/// The helper Shortcut bridge for one request. `launchesNotes` is for commands that skip the caller's
/// separate warm-up request.
func notesShortcutsBridge(
    _ host: WarmHostInvocation?, _ environment: any SystemEnvironment, launchesNotes: Bool = false
) throws -> (bridge: NotesShortcutsBridge, host: WarmHostInvocation) {
    let descriptor = CobbleNotesDomain.descriptor
    guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
    let bridge = NotesShortcutsBridge(
        serviceConfiguration: .init(config: host.context.config, scopeRule: host.context.scopeRule,
                                    environment: environment),
        launcher: LiveNotesAppLauncher(launchIfNeeded: launchesNotes),
        executor: host.service(NotesSerialExecutor.self, of: descriptor) ?? NotesSerialExecutor()
    )
    return (bridge, host)
}

extension CommandRoute {
    /// A change made through the opt-in helper Shortcut, serialized on the `notes` Write Lane.
    static func notesRich(
        _ context: NotesWriteContext, dryRun: Bool,
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments },
        execute: @escaping (NotesShortcutsBridge, WarmHostInvocation) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        notesLaneWrite(context, dryRun: dryRun, forwarded: forwarded) { _, environment, host in
            let resolved = try notesShortcutsBridge(host, environment)
            return try await execute(resolved.bridge, resolved.host)
        }
    }
}

/// Only the caller opens input files: their text is forwarded inline under `flag`.
private func forwardingFile(
    _ file: String?, as flag: String, after fixed: [String], _ call: CallerHandoff
) throws -> [String] {
    guard let file else { return call.arguments }
    let path = SmithPaths.resolvePath(file, relativeTo: call.callerCwd)
    return fixed + [flag + "=" + (try String(contentsOfFile: path, encoding: .utf8))]
}

private func requireInline(_ value: String?) throws -> String {
    guard let value else {
        throw SmithError(code: "invalid_body_source", message: "The caller must read input files.",
                         exitCode: .usageError)
    }
    return value
}

struct NotesAppend: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "append", abstract: "Append text to a Note, keeping its checklists, tables, and attachments.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Text to append.") var text: String?
    @Option(help: "Read the text from a UTF-8 file.") var file: String?
    @Flag(help: "Interpret the text as Markdown.") var markdown = false
    @Option(help: "Append under this Note Section heading.") var section: String?
    @Flag(help: "Insert at the start instead of the end.") var prepend = false
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false

    func validate() throws {
        guard (text == nil) != (file == nil) else { throw ValidationError("Pass exactly one of --text or --file.") }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "append", targetId: id), dryRun: dryRun, forwarded: forwarded) { bridge, _ in
            try await renderPage(bridge.append(.init(
                id: id, text: requireInline(text), markdown: markdown, section: section, prepend: prepend,
                ifRevision: ifRevision, dryRun: dryRun
            )))
        }
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        var fixed = ["notes", "append", id]
        if let view = viewOptions.view { fixed.append("--view=" + view.rawValue) }
        if markdown { fixed.append("--markdown") }
        if let section { fixed.append("--section=" + section) }
        if prepend { fixed.append("--prepend") }
        if let ifRevision { fixed.append("--if-revision=" + ifRevision) }
        if dryRun { fixed.append("--dry-run") }
        return try forwardingFile(file, as: "--text", after: fixed, call)
    }
}

/// Flags shared by `cobble notes pin` and `cobble notes unpin`.
struct NotesPinOptions: ParsableArguments {
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false

    func route(pinned: Bool) -> CommandRoute {
        let request = NotesPinRequest(id: id, pinned: pinned, ifRevision: ifRevision, dryRun: dryRun)
        let context = NotesWriteContext(operation: pinned ? "pin" : "unpin", targetId: id)
        return .notesRich(context, dryRun: dryRun) { bridge, _ in
            try await SmithRenderer.renderList(bridge.setPinned(request))
        }
    }
}

struct NotesPin: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "pin", abstract: "Pin a Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var target: NotesPinOptions
    var route: CommandRoute { target.route(pinned: true) }
}

struct NotesUnpin: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "unpin", abstract: "Unpin a Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var target: NotesPinOptions
    var route: CommandRoute { target.route(pinned: false) }
}

struct NotesAttach: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "attach", abstract: "Attach a file to a Note.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "File to attach.") var file: String?
    @Option(help: .hidden) var fileName: String?
    @Option(help: .hidden) var fileBase64: String?
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false

    func validate() throws {
        let hasInline = fileName != nil && fileBase64 != nil
        guard (file != nil) != hasInline, (fileName == nil) == (fileBase64 == nil) else {
            throw ValidationError("Pass --file with the local file to attach.")
        }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "attach", targetId: id), dryRun: dryRun, forwarded: forwarded) { bridge, _ in
            guard file == nil, let fileName, let fileBase64, let data = Data(base64Encoded: fileBase64) else {
                throw SmithError(
                    code: "invalid_attachment_source", message: "The caller must read attachment files.",
                    exitCode: .usageError
                )
            }
            return try await renderPage(bridge.attach(.init(
                id: id, fileName: fileName, fileData: data, ifRevision: ifRevision, dryRun: dryRun
            )))
        }
    }

    /// Only the caller opens `--file`, with `O_NOFOLLOW`, so the Permission Host never reads a path under FDA.
    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard let file else { return call.arguments }
        let path = SmithPaths.resolvePath(file, relativeTo: call.callerCwd)
        let data = try Self.readCallerRegularFile(at: path)
        var args = ["notes", "attach", id]
        if let view = viewOptions.view { args.append("--view=" + view.rawValue) }
        args.append("--file-name=" + URL(fileURLWithPath: path).lastPathComponent)
        args.append("--file-base64=" + data.base64EncodedString())
        if let ifRevision { args.append("--if-revision=" + ifRevision) }
        if dryRun { args.append("--dry-run") }
        return args
    }

    private static func readCallerRegularFile(at path: String) throws -> Data {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ELOOP {
                throw SmithError(code: "invalid_attachment_file",
                                 message: "Attach a regular file, not a folder or link.", exitCode: .usageError)
            }
            if errno == ENOENT {
                throw SmithError(code: "not_found", message: "The requested attachment file was not found.",
                                 exitCode: .notFound)
            }
            throw SmithError(code: "permission_denied",
                             message: "The caller does not have permission to read that attachment file.",
                             exitCode: .permissionOrGuardBlocked)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw SmithError(code: "invalid_attachment_file",
                             message: "Attach a regular file, not a folder or link.", exitCode: .usageError)
        }
        let maxBytes = NotesAttachRequest.maxInlineBytes
        guard Int64(info.st_size) <= Int64(maxBytes) else {
            throw SmithError(code: "attachment_too_large",
                             message: "Attachment exceeds the 25 MiB limit.", exitCode: .usageError)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else {
                throw SmithError(code: "invalid_attachment_file",
                                 message: "Could not read attachment file.", exitCode: .runtimeOrUncertainFailure)
            }
            if count == 0 { break }
            guard data.count + count <= maxBytes else {
                throw SmithError(code: "attachment_too_large",
                                 message: "Attachment exceeds the 25 MiB limit.", exitCode: .usageError)
            }
            data.append(buffer, count: count)
        }
        return data
    }
}

struct NotesChecklist: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "checklist", abstract: "Add Checklist Items to a Note, or change one item's state.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Checklist Item text to add; repeat for several.") var add: [String] = []
    @Option(help: "Checklist Item identifier or text to change.") var item: String?
    @Option(help: "New state for --item: check, uncheck, or toggle.") var state: NotesChecklistStateChange?
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false

    func validate() throws {
        guard add.isEmpty == (item != nil), (item == nil) == (state == nil) else {
            throw ValidationError("Pass --add one or more times, or --item together with --state.")
        }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "checklist", targetId: id), dryRun: dryRun) { bridge, _ in
            try await renderPage(bridge.checklist(.init(
                id: id, addItems: add, itemTarget: item, state: state, ifRevision: ifRevision, dryRun: dryRun
            )))
        }
    }
}

struct NotesTable: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "table", abstract: "Add tables to a Note.",
                                                    subcommands: [Create.self])

    struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Append a table built from CSV rows.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Note identifier.") var id: String
        @Option(help: "CSV rows.") var csv: String?
        @Option(help: "Read CSV rows from a UTF-8 file.") var csvFile: String?
        @Option(help: "Line of text placed above the table.") var name: String?
        @Option(help: "Expected Note revision.") var ifRevision: String?
        @Flag(help: "Preview this write.") var dryRun = false

        func validate() throws {
            guard (csv == nil) != (csvFile == nil) else {
                throw ValidationError("Pass exactly one of --csv or --csv-file.")
            }
        }

        var route: CommandRoute {
            let context = NotesWriteContext(operation: "table.create", targetId: id)
            return .notesRich(context, dryRun: dryRun, forwarded: forwarded) { bridge, _ in
                try await renderPage(bridge.createTable(.init(
                    id: id, csv: requireInline(csv), name: name, ifRevision: ifRevision, dryRun: dryRun
                )))
            }
        }

        func forwarded(_ call: CallerHandoff) throws -> [String] {
            var fixed = ["notes", "table", "create", id]
            if let view = viewOptions.view { fixed.append("--view=" + view.rawValue) }
            if let name { fixed.append("--name=" + name) }
            if let ifRevision { fixed.append("--if-revision=" + ifRevision) }
            if dryRun { fixed.append("--dry-run") }
            return try forwardingFile(csvFile, as: "--csv", after: fixed, call)
        }
    }
}

/// Flags shared by `cobble notes tag add` and `cobble notes tag remove`.
struct NotesTagOptions: ParsableArguments {
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Note Tag, with or without #; repeat for several.") var tag: [String] = []
    @Option(help: "Expected Note revision.") var ifRevision: String?
    @Flag(help: "Preview this write.") var dryRun = false

    func validate() throws {
        guard !tag.isEmpty else { throw ValidationError("Pass --tag at least once.") }
    }

    func route(adding: Bool) -> CommandRoute {
        let request = NotesTagMutationRequest(
            id: id, tags: tag, adding: adding, ifRevision: ifRevision, dryRun: dryRun
        )
        let context = NotesWriteContext(operation: adding ? "tag.add" : "tag.remove", targetId: id)
        return .notesRich(context, dryRun: dryRun) { bridge, _ in
            try await SmithRenderer.renderList(bridge.mutateTags(request))
        }
    }
}

struct NotesTag: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tag", abstract: "Add or remove Note Tags.",
                                                    subcommands: [Add.self, Remove.self])

    struct Add: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Add Note Tags to a Note.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var target: NotesTagOptions
        var route: CommandRoute { target.route(adding: true) }
    }

    struct Remove: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Remove Note Tags from a Note.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var target: NotesTagOptions
        var route: CommandRoute { target.route(adding: false) }
    }
}

struct NotesLink: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "link", abstract: "Add Note Links.",
                                                    subcommands: [Add.self])

    struct Add: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Append a Note Link to another Note.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Note identifier.") var id: String
        @Option(help: "Identifier of the Note to link to.") var target: String
        @Option(help: "Link text; the linked Note's title when omitted.") var label: String?
        @Option(help: "Expected Note revision.") var ifRevision: String?
        @Flag(help: "Preview this write.") var dryRun = false
        var route: CommandRoute {
            .notesRich(.init(operation: "link.add", targetId: id), dryRun: dryRun) { bridge, _ in
                try await renderPage(bridge.addLink(.init(
                    id: id, targetNoteId: target, label: label, ifRevision: ifRevision, dryRun: dryRun
                )))
            }
        }
    }
}
