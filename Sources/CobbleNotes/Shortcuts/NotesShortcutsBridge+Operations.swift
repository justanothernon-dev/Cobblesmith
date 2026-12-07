import Darwin
import Foundation
import SmithCore

extension NotesShortcutsBridge {
    public func append(_ request: NotesAppendRequest) async throws -> WritePage {
        guard !request.text.isEmpty else { throw NotesErrors.usage("empty_text", "Supply text to append.") }
        var operations: [NotesRichOperation] = [.append]
        if request.markdown { operations.append(.appendMarkdown) }
        if request.section != nil { operations.append(.appendSection) }
        let target = NotesRichTarget(
            id: request.id, action: "append", ifRevision: request.ifRevision, dryRun: request.dryRun
        )
        return try await performRich(target, requiring: operations) { _, _ in
            [NotesRichStep(
                action: request.markdown ? "append-markdown" : "append-text", text: request.text,
                section: request.section ?? "", prepend: request.prepend
            ) { before, after in after.bodyChanged(since: before) }]
        }
    }

    public func setPinned(_ request: NotesPinRequest) async throws -> WritePage {
        let target = NotesRichTarget(
            id: request.id, action: request.pinned ? "pin" : "unpin", ifRevision: request.ifRevision,
            dryRun: request.dryRun
        )
        return try await performRich(target, requiring: [.pin]) { _, _ in
            [NotesRichStep(action: "set-pinned", change: request.pinned ? "add" : "remove") { _, after in
                after.pinned == request.pinned
            }]
        }
    }

    public func attach(_ request: NotesAttachRequest) async throws -> WritePage {
        let target = NotesRichTarget(
            id: request.id, action: "attach", ifRevision: request.ifRevision, dryRun: request.dryRun
        )
        return try await performRich(target, requiring: [.attach]) { _, _ in
            if let data = request.fileData {
                guard data.count <= NotesAttachRequest.maxInlineBytes else {
                    throw NotesErrors.usage("attachment_too_large", "Attachment exceeds the 25 MiB limit.")
                }
                let rawName = request.fileName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !rawName.isEmpty, rawName != ".", rawName != "..",
                      !rawName.contains("/"), !rawName.contains("\0") else {
                    throw NotesErrors.usage("invalid_attachment_file", "Supply a valid attachment filename.")
                }
                return [NotesRichStep(action: "add-file", attachmentData: (name: rawName, data: data)) {
                    !$1.attachmentIDs.subtracting($0.attachmentIDs).isEmpty
                }]
            }
            guard let filePath = request.filePath else {
                throw NotesErrors.usage("invalid_attachment_file", "Supply an attachment file.")
            }
            var info = stat()
            guard filePath.hasPrefix("/"), lstat(filePath, &info) == 0 else {
                throw NotesErrors.notFound("attachment file")
            }
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw NotesErrors.usage("invalid_attachment_file", "Attach a regular file, not a folder or link.")
            }
            return [NotesRichStep(action: "add-file", attachmentURL: URL(fileURLWithPath: filePath)) {
                !$1.attachmentIDs.subtracting($0.attachmentIDs).isEmpty
            }]
        }
    }

    public func checklist(_ request: NotesChecklistRequest) async throws -> WritePage {
        let items = request.addItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let target = NotesRichTarget(
            id: request.id, action: "checklist", ifRevision: request.ifRevision, dryRun: request.dryRun
        )
        switch (items.isEmpty, request.itemTarget, request.state) {
        case let (true, item?, .some):
            return try await changeChecklistState(target, item: item)
        case (false, nil, nil) where !items.contains(""):
            return try await performRich(target, requiring: [.checklistAdd]) { _, _ in
                items.map { text in
                    NotesRichStep(action: "create-checklist-item", text: text) { before, after in
                        (after.item.checklists ?? []).contains { item in
                            !before.checklistIDs.contains(item.id.uppercased()) && !item.checked
                                && item.text.trimmingCharacters(in: .whitespacesAndNewlines) == text
                        }
                    }
                }
            }
        default:
            throw NotesErrors.usage(
                "invalid_checklist_request", "Supply nonempty items to add, or one item together with a state."
            )
        }
    }

    /// The target must name exactly one Checklist Item before the capability gate is consulted. The v1
    /// workflow embeds no state action, because Shortcuts on macOS 27 refuses to import a workflow that does.
    private func changeChecklistState(_ target: NotesRichTarget, item: String) async throws -> WritePage {
        let wanted = item.trimmingCharacters(in: .whitespacesAndNewlines)
        let state = try serviceConfiguration.withWriteReader(NotesWriteTargets(note: target.id), requireWAL: false) {
            try $0.richState(target.id, action: target.action, guarding: .write(revision: target.ifRevision))
        }
        let matches = (state.item.checklists ?? []).filter { candidate in
            candidate.id.caseInsensitiveCompare(wanted) == .orderedSame
                || candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(wanted) == .orderedSame
        }
        guard matches.count <= 1 else {
            throw NotesErrors.blocked(
                "ambiguous_checklist_item",
                "More than one Checklist Item matches; pass the item's identifier instead of its text."
            )
        }
        guard !matches.isEmpty else { throw NotesErrors.notFound("Checklist Item") }
        try probe.requireSupport(for: .checklistState)
        throw NotesErrors.intentUnavailable("This helper Shortcut version cannot change Checklist Item state.")
    }

    public func createTable(_ request: NotesTableCreateRequest) async throws -> WritePage {
        let rows = try NotesRichContent.parseCSV(request.csv)
        let html = NotesRichContent.tableHTML(rows: rows, name: request.name)
        let expected = rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        let target = NotesRichTarget(
            id: request.id, action: "table.create", ifRevision: request.ifRevision, dryRun: request.dryRun
        )
        return try await performRich(target, requiring: [.tableCreate]) { _, _ in
            [NotesRichStep(action: "append-html", text: html) { before, after in
                (after.item.tables ?? []).contains { table in
                    !before.tableIDs.contains(table.attachmentId.uppercased())
                        && table.rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } } == expected
                }
            }]
        }
    }

    public func mutateTags(_ request: NotesTagMutationRequest) async throws -> WritePage {
        var seen: Set<String> = []
        let tags = request.tags.map(NotesMarkdownRenderer.normalizedTag).filter { seen.insert($0).inserted }
        guard !tags.isEmpty, !tags.contains(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) else {
            throw NotesErrors.usage("invalid_tag", "Supply one-word Note Tags.")
        }
        let adding = request.adding
        let target = NotesRichTarget(
            id: request.id, action: adding ? "tag.add" : "tag.remove", ifRevision: request.ifRevision,
            dryRun: request.dryRun
        )
        return try await performRich(target, requiring: [adding ? .tagAdd : .tagRemove]) { _, _ in
            tags.map { tag in
                NotesRichStep(action: adding ? "add-tag" : "remove-tag", tag: tag) { _, after in
                    after.tags.contains(tag) == adding
                }
            }
        }
    }

    public func addLink(_ request: NotesLinkAddRequest) async throws -> WritePage {
        let target = NotesRichTarget(
            id: request.id, action: "link.add", ifRevision: request.ifRevision, dryRun: request.dryRun
        )
        return try await performRich(target, requiring: [.linkAdd]) { reader, _ in
            // A Note outside the caller's accounts answers exactly like a missing one.
            let linked = try reader.note(matching: request.targetNoteId)
            let identifier = linked.identifier.uppercased()
            let html = NotesRichContent.linkHTML(
                targetIdentifier: identifier, label: request.label ?? linked.title
            )
            return [NotesRichStep(action: "append-html", text: html) { before, after in
                after.bodyChanged(since: before) && (after.item.links ?? []).contains { link in
                    link.targetNoteId?.uppercased() == identifier || link.url.uppercased().contains(identifier)
                }
            }]
        }
    }
}
