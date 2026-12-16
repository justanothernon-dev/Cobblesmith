import Foundation
import SmithCore

extension NotesShortcutsBridge {
    public func append(
        id: String, text: String, markdown: Bool, section: String?, prepend: Bool
    ) async throws -> WritePage {
        guard !text.isEmpty else { throw NotesErrors.usage("empty_text", "Supply text to append.") }
        var operations: [NotesRichOperation] = [.append]
        if markdown { operations.append(.appendMarkdown) }
        if section != nil { operations.append(.appendSection) }
        let target = NotesRichTarget(id: id, action: "append")
        return try await performRich(target, requiring: operations) { _, _ in
            [NotesRichStep(
                action: markdown ? "append-markdown" : "append-text", text: text,
                section: section ?? "", prepend: prepend
            ) { before, after in after.bodyChanged(since: before) }]
        }
    }

    public func setPinned(id: String, pinned: Bool) async throws -> WritePage {
        let target = NotesRichTarget(id: id, action: pinned ? "pin" : "unpin")
        return try await performRich(target, requiring: [.pin]) { _, _ in
            [NotesRichStep(action: "set-pinned", change: pinned ? "add" : "remove") { _, after in
                after.pinned == pinned
            }]
        }
    }

    public func attach(id: String, fileData: Data, filename: String) async throws -> WritePage {
        guard fileData.count <= Self.maxInlineAttachmentBytes else {
            throw NotesErrors.usage("attachment_too_large", "Attachment exceeds the 25 MiB limit.")
        }
        let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NotesAttachmentResolver.isSafeComponent(name) else {
            throw NotesErrors.usage("invalid_attachment_file", "Supply a valid attachment filename.")
        }
        let target = NotesRichTarget(id: id, action: "attachment.add")
        return try await performRich(target, requiring: [.attach]) { _, _ in
            [NotesRichStep(action: "add-file", attachmentData: (name: name, data: fileData)) {
                !$1.attachmentIDs.subtracting($0.attachmentIDs).isEmpty
            }]
        }
    }

    /// Adds each item as its own Shortcut step, in order.
    public func checklist(id: String, addItems: [String]) async throws -> WritePage {
        let items = addItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !items.isEmpty, !items.contains("") else {
            throw NotesErrors.usage("invalid_checklist_request", "Supply nonempty Checklist Items to add.")
        }
        let target = NotesRichTarget(id: id, action: "checklist")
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

    /// Adds, then removes, each Note Tag as its own Shortcut step. Removing skips tags the Note does not carry,
    /// so Shortcuts never creates a tag only to remove it.
    public func tag(id: String, adding: [String], removing: [String]) async throws -> WritePage {
        let adding = try Self.normalizedTags(adding)
        let removing = try Self.normalizedTags(removing)
        guard !adding.isEmpty || !removing.isEmpty else {
            throw NotesErrors.usage("invalid_tag", "Supply one-word Note Tags.")
        }
        guard Self.overlappingTags(adding: adding, removing: removing).isEmpty else {
            throw NotesErrors.usage("invalid_tag", Self.overlappingTagsMessage)
        }
        let requiring = (adding.isEmpty ? [] : [NotesRichOperation.tagAdd])
            + (removing.isEmpty ? [] : [NotesRichOperation.tagRemove])
        let target = NotesRichTarget(id: id, action: "tag")
        return try await performRich(target, requiring: requiring) { _, state in
            let steps = adding.map { (tag: $0, add: true) }
                + removing.filter(state.tags.contains).map { (tag: $0, add: false) }
            return steps.map { step in
                NotesRichStep(action: step.add ? "add-tag" : "remove-tag", tag: step.tag) { _, after in
                    after.tags.contains(step.tag) == step.add
                }
            }
        }
    }

    public static let overlappingTagsMessage = "Pass each Note Tag to only one of --add or --remove."

    /// Note Tags named by both lists once normalized (`#Launch` and `launch` are one tag). Adding and removing one
    /// tag would make the outcome depend on step order, so callers refuse any overlap.
    public static func overlappingTags(adding: [String], removing: [String]) -> Set<String> {
        Set(adding.map(NotesMarkdownRenderer.normalizedTag))
            .intersection(removing.map(NotesMarkdownRenderer.normalizedTag))
    }

    private static func normalizedTags(_ tags: [String]) throws -> [String] {
        var seen: Set<String> = []
        let tags = tags.map(NotesMarkdownRenderer.normalizedTag).filter { seen.insert($0).inserted }
        guard !tags.contains(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) else {
            throw NotesErrors.usage("invalid_tag", "Supply one-word Note Tags.")
        }
        return tags
    }
}
