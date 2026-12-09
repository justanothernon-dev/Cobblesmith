import Foundation
import SmithCore

/// Static capability probe over `Notes.app`'s world-readable `extract.actionsdata` metadata.
public struct NotesAppIntentsProbe: Sendable {
    public static let defaultMetadataURL = URL(
        fileURLWithPath: "/System/Applications/Notes.app/Contents/Resources/Metadata.appintents/extract.actionsdata"
    )

    /// The Notes App Intents the helper Shortcut can call.
    static let knownActions = [
        "AddFileAttachmentLinkAction", "AddTagsToNotesLinkAction", "AppendToNoteLinkAction",
        "CreateChecklistItemLinkAction", "CreateNoteLinkAction", "CreateTagLinkAction", "PinNotesLinkAction",
        "RemoveTagsFromNotesLinkAction"
    ]

    public let metadataURL: URL

    /// Parses the metadata on every call: about a millisecond against writes that take seconds.
    public init(metadataURL: URL = Self.defaultMetadataURL) {
        self.metadataURL = metadataURL
    }

    public func inspect() -> NotesAppIntentsProbeResult {
        guard let actions = loadActions() else {
            return NotesAppIntentsProbeResult(metadataPresent: false, missingRequirements: ["extract.actionsdata"])
        }
        let missing = Set(NotesRichOperation.allCases.flatMap { Self.missing(for: $0, in: actions) })
        return NotesAppIntentsProbeResult(
            metadataPresent: true,
            availableActions: Self.knownActions.filter { actions[$0] != nil }.sorted(),
            missingRequirements: missing.sorted()
        )
    }

    public func requireSupport(for operation: NotesRichOperation) throws {
        guard let actions = loadActions() else {
            throw NotesErrors.intentUnavailable("Notes App Intents metadata could not be read on this Mac.")
        }
        let missing = Self.missing(for: operation, in: actions)
        guard missing.isEmpty else {
            throw NotesErrors.intentUnavailable(
                "Notes on this Mac lacks what this command needs: \(missing.joined(separator: ", "))."
            )
        }
    }

    /// Action identifier to parameter names, or `nil` when the metadata file is missing or unreadable.
    private func loadActions() -> [String: Set<String>]? {
        guard let data = try? Data(contentsOf: metadataURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actions = json["actions"] as? [String: Any] else { return nil }
        return actions.mapValues { value in
            let parameters = (value as? [String: Any])?["parameters"] as? [[String: Any]] ?? []
            return Set(parameters.compactMap { $0["name"] as? String })
        }
    }

    /// The actions and parameters each operation needs; a PDF export needs only readable metadata.
    private static let requirements: [NotesRichOperation: [String: [String]]] = [
        .createMarkdown: ["CreateNoteLinkAction": ["interpretAsMarkdown"]],
        .append: ["AppendToNoteLinkAction": ["entity", "text", "operation"]],
        .appendMarkdown: ["AppendToNoteLinkAction": ["interpretAsMarkdown"]],
        .appendSection: ["AppendToNoteLinkAction": ["section"]],
        .pin: ["PinNotesLinkAction": ["operation", "entities"]],
        .attach: ["AddFileAttachmentLinkAction": ["file", "note"]],
        .checklistAdd: ["CreateChecklistItemLinkAction": ["name", "noteEntity"]],
        .tableCreate: ["AppendToNoteLinkAction": ["entity", "text", "interpretAsMarkdown"]],
        .linkAdd: ["AppendToNoteLinkAction": ["entity", "text", "interpretAsMarkdown"]],
        .tagAdd: ["CreateTagLinkAction": ["name"], "AddTagsToNotesLinkAction": ["notes", "tags"]],
        .tagRemove: ["CreateTagLinkAction": ["name"], "RemoveTagsFromNotesLinkAction": ["notes", "tags"]]
    ]

    /// Missing actions as `Action` and missing parameters as `Action.parameter`.
    private static func missing(for operation: NotesRichOperation, in actions: [String: Set<String>]) -> [String] {
        (requirements[operation] ?? [:]).sorted { $0.key < $1.key }.flatMap { action, parameters -> [String] in
            guard let present = actions[action] else { return [action] }
            return parameters.filter { !present.contains($0) }.map { action + "." + $0 }
        }
    }
}
