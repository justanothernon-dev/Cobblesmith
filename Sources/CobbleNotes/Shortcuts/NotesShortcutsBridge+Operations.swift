import Foundation
import SmithCore

extension NotesShortcutsBridge {
    // swiftlint:disable:next function_parameter_count
    public func append(
        id: String, text: String, markdown: Bool, section: String?, prepend: Bool, ifRevision: String?
    ) async throws -> WritePage {
        guard !text.isEmpty else { throw NotesErrors.usage("empty_text", "Supply text to append.") }
        var operations: [NotesRichOperation] = [.append]
        if markdown { operations.append(.appendMarkdown) }
        if section != nil { operations.append(.appendSection) }
        let target = NotesRichTarget(id: id, action: "append", ifRevision: ifRevision)
        return try await performRich(target, requiring: operations) { _, _ in
            [NotesRichStep(
                action: markdown ? "append-markdown" : "append-text", text: text,
                section: section ?? "", prepend: prepend
            ) { before, after in after.bodyChanged(since: before) }]
        }
    }

    public func setPinned(id: String, pinned: Bool, ifRevision: String?) async throws -> WritePage {
        let target = NotesRichTarget(id: id, action: pinned ? "pin" : "unpin", ifRevision: ifRevision)
        return try await performRich(target, requiring: [.pin]) { _, _ in
            [NotesRichStep(action: "set-pinned", change: pinned ? "add" : "remove") { _, after in
                after.pinned == pinned
            }]
        }
    }

    public func attach(id: String, fileData: Data, filename: String, ifRevision: String?) async throws -> WritePage {
        guard fileData.count <= Self.maxInlineAttachmentBytes else {
            throw NotesErrors.usage("attachment_too_large", "Attachment exceeds the 25 MiB limit.")
        }
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw NotesErrors.usage("invalid_attachment_file", "Supply a valid attachment filename.")
        }
        let target = NotesRichTarget(id: id, action: "attach", ifRevision: ifRevision)
        return try await performRich(target, requiring: [.attach]) { _, _ in
            [NotesRichStep(action: "add-file", attachmentData: (name: name, data: fileData)) {
                !$1.attachmentIDs.subtracting($0.attachmentIDs).isEmpty
            }]
        }
    }

    /// Adds each item as its own Shortcut step, in order.
    public func checklist(id: String, addItems: [String], ifRevision: String?) async throws -> WritePage {
        let items = addItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !items.isEmpty, !items.contains("") else {
            throw NotesErrors.usage("invalid_checklist_request", "Supply nonempty Checklist Items to add.")
        }
        let target = NotesRichTarget(id: id, action: "checklist", ifRevision: ifRevision)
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
    }

    /// Appends the CSV as a Markdown table, which Notes turns into a native table.
    public func createTable(id: String, csv: String, name: String?, ifRevision: String?) async throws -> WritePage {
        let rows = try NotesRichContent.parseCSV(csv)
        let markdown = NotesRichContent.tableMarkdown(rows: rows, name: name)
        let expected = rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        let target = NotesRichTarget(id: id, action: "table.create", ifRevision: ifRevision)
        return try await performRich(target, requiring: [.tableCreate]) { _, _ in
            [NotesRichStep(action: "append-markdown", text: markdown) { before, after in
                (after.item.tables ?? []).contains { table in
                    !before.tableIDs.contains(table.attachmentId.uppercased())
                        && table.rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } } == expected
                }
            }]
        }
    }

    /// Removing skips tags the Note does not carry, so Shortcuts never creates a tag only to remove it.
    public func mutateTags(id: String, tags: [String], adding: Bool, ifRevision: String?) async throws -> WritePage {
        var seen: Set<String> = []
        let tags = tags.map(NotesMarkdownRenderer.normalizedTag).filter { seen.insert($0).inserted }
        guard !tags.isEmpty, !tags.contains(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) else {
            throw NotesErrors.usage("invalid_tag", "Supply one-word Note Tags.")
        }
        let target = NotesRichTarget(id: id, action: adding ? "tag.add" : "tag.remove", ifRevision: ifRevision)
        return try await performRich(target, requiring: [adding ? .tagAdd : .tagRemove]) { _, state in
            tags.filter { adding || state.tags.contains($0) }.map { tag in
                NotesRichStep(action: adding ? "add-tag" : "remove-tag", tag: tag) { _, after in
                    after.tags.contains(tag) == adding
                }
            }
        }
    }

    /// Appends a Markdown link to the target Note, which Notes turns into a native Note Link.
    public func addLink(
        id: String, targetNoteId: String, label: String?, ifRevision: String?
    ) async throws -> WritePage {
        let target = NotesRichTarget(id: id, action: "link.add", ifRevision: ifRevision)
        return try await performRich(target, requiring: [.linkAdd]) { reader, _ in
            // A Note outside the caller's accounts answers exactly like a missing one.
            let linked = try reader.note(matching: targetNoteId)
            let identifier = linked.identifier.uppercased()
            let markdown = NotesRichContent.linkMarkdown(
                targetIdentifier: identifier.lowercased(), label: label ?? linked.title
            )
            return [NotesRichStep(action: "append-markdown", text: markdown) { before, after in
                after.bodyChanged(since: before) && (after.item.links ?? []).contains { link in
                    link.targetNoteId?.uppercased() == identifier || link.url.uppercased().contains(identifier)
                }
            }]
        }
    }
}
