import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

/// The helper Shortcut bridge for one request.
func notesShortcutsBridge(
    _ host: WarmHostInvocation?, _ environment: any SystemEnvironment
) throws -> (bridge: NotesShortcutsBridge, host: WarmHostInvocation) {
    let descriptor = CobbleNotesDomain.descriptor
    guard let host else { throw SmithError.directNotAllowed(domainId: descriptor.id) }
    let bridge = NotesShortcutsBridge(
        serviceConfiguration: .init(config: host.context.config, environment: environment)
    )
    return (bridge, host)
}

extension CommandRoute {
    /// A change made through the opt-in helper Shortcut, serialized on the `notes` Write Lane.
    static func notesRich(
        _ context: NotesWriteContext,
        forwarded: @escaping (CallerHandoff) throws -> [String] = { $0.arguments },
        execute: @escaping (NotesShortcutsBridge, WarmHostInvocation) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        notesLaneWrite(context, forwarded: forwarded) { _, environment, host in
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
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Text to append.") var body: String?
    @Option(help: "Read the text from a UTF-8 file.") var bodyFile: String?
    @Flag(help: "Interpret the text as Markdown, including tables and applenotes:// Note Links.") var markdown = false
    @Option(help: "Append under this Note Section heading.") var section: String?
    @Flag(help: "Insert at the start instead of the end.") var prepend = false

    func validate() throws {
        guard (body == nil) != (bodyFile == nil) else {
            throw ValidationError("Pass exactly one of --body or --body-file.")
        }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "append", targetId: id), forwarded: forwarded) { bridge, _ in
            try await renderPage(bridge.append(
                id: id, text: requireInline(body), markdown: markdown, section: section, prepend: prepend
            ))
        }
    }

    func forwarded(_ call: CallerHandoff) throws -> [String] {
        var fixed = ["notes", "append", id]
        if markdown { fixed.append("--markdown") }
        if let section { fixed.append("--section=" + section) }
        if prepend { fixed.append("--prepend") }
        return try forwardingFile(bodyFile, as: "--body", after: fixed, call)
    }
}

struct NotesPin: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "pin", abstract: "Pin or unpin a Note.")
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "true to pin, false to unpin.") var pinned: Bool
    var route: CommandRoute {
        let (id, pinned) = (id, pinned)
        return .notesRich(.init(operation: pinned ? "pin" : "unpin", targetId: id)) { bridge, _ in
            try await SmithRenderer.renderList(bridge.setPinned(id: id, pinned: pinned))
        }
    }
}

struct NotesAttachmentAdd: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Attach a file to a Note.")
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Note identifier.") var noteId: String
    @Option(help: "File to attach.") var file: String?
    @Option(help: .hidden) var fileName: String?
    @Option(help: .hidden) var fileBase64: String?

    func validate() throws {
        let hasInline = fileName != nil && fileBase64 != nil
        guard (file != nil) != hasInline, (fileName == nil) == (fileBase64 == nil) else {
            throw ValidationError("Pass --file with the local file to attach.")
        }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "attachment.add", targetId: noteId), forwarded: forwarded) { bridge, _ in
            guard file == nil, let fileName, let fileBase64, let data = Data(base64Encoded: fileBase64) else {
                throw SmithError(
                    code: "invalid_attachment_source", message: "The caller must read attachment files.",
                    exitCode: .usageError
                )
            }
            return try await renderPage(bridge.attach(id: noteId, fileData: data, filename: fileName))
        }
    }

    /// Only the caller opens `--file`, with `O_NOFOLLOW`, so the Permission Host never reads a path under FDA.
    func forwarded(_ call: CallerHandoff) throws -> [String] {
        guard let file else { return call.arguments }
        let path = SmithPaths.resolvePath(file, relativeTo: call.callerCwd)
        let data = try Self.readCallerRegularFile(at: path)
        return [
            "notes", "attachment", "add", noteId,
            "--file-name=" + URL(fileURLWithPath: path).lastPathComponent,
            "--file-base64=" + data.base64EncodedString()
        ]
    }

    private static func readCallerRegularFile(at path: String) throws -> Data {
        do {
            return try SmithPathSafety.readRegularFileNoFollow(
                at: path, maxBytes: Int64(NotesShortcutsBridge.maxInlineAttachmentBytes)
            )
        } catch .symlink, .notRegularFile {
            throw SmithError(code: "invalid_attachment_file",
                             message: "Attach a regular file, not a folder or link.", exitCode: .usageError)
        } catch .notFound {
            throw SmithError(code: "not_found", message: "The requested attachment file was not found.",
                             exitCode: .notFound)
        } catch .permissionDenied {
            throw SmithError(code: "permission_denied",
                             message: "The caller does not have permission to read that attachment file.",
                             exitCode: .permissionOrGuardBlocked)
        } catch .tooLarge {
            throw SmithError(code: "attachment_too_large",
                             message: "Attachment exceeds the 25 MiB limit.", exitCode: .usageError)
        } catch {
            throw SmithError(code: "invalid_attachment_file",
                             message: "Could not read attachment file.", exitCode: .runtimeOrUncertainFailure)
        }
    }
}

struct NotesChecklist: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "checklist", abstract: "Add Checklist Items to a Note.")
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Checklist Item text to add; repeat for several.") var add: [String] = []

    func validate() throws {
        guard !add.isEmpty else { throw ValidationError("Pass --add one or more times.") }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "checklist", targetId: id)) { bridge, _ in
            try await renderPage(bridge.checklist(id: id, addItems: add))
        }
    }
}

struct NotesTag: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "tag", abstract: "Add or remove Note Tags.")
    @OptionGroup var options: CobbleOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Note Tag to add, with or without #; repeat for several.") var add: [String] = []
    @Option(help: "Note Tag to remove, with or without #; repeat for several.") var remove: [String] = []

    func validate() throws {
        guard !add.isEmpty || !remove.isEmpty else { throw ValidationError("Pass --add or --remove at least once.") }
        guard NotesShortcutsBridge.overlappingTags(adding: add, removing: remove).isEmpty else {
            throw ValidationError(NotesShortcutsBridge.overlappingTagsMessage)
        }
    }

    var route: CommandRoute {
        .notesRich(.init(operation: "tag", targetId: id)) { bridge, _ in
            try await SmithRenderer.renderList(bridge.tag(id: id, adding: add, removing: remove))
        }
    }
}
