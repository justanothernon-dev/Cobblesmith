import Foundation
import GrannyCore

public extension ReminderSubtaskDraft {
    static func parse(_ value: String) throws -> ReminderSubtaskDraft {
        guard value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") else {
            return ReminderSubtaskDraft(title: value)
        }
        struct Child: Decodable {
            let title: String
            let notes: String?
            let due: String?
            let priority: String?
            let flagged: Bool?
            let tags: [String]?
        }
        do {
            let data = Data(value.utf8)
            let fields: Set<String> = ["title", "notes", "due", "priority", "flagged", "tags"]
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys).isSubset(of: fields) else {
                throw RemindersPhase0.usage("invalid_subtask", "Unknown Subtask field.")
            }
            let child = try JSONDecoder().decode(Child.self, from: data)
            return ReminderSubtaskDraft(title: child.title, notes: child.notes, due: child.due,
                                       priority: child.priority, flagged: child.flagged, tags: child.tags ?? [])
        } catch {
            throw GrannyError(code: "invalid_subtask", message: "Expected a Subtask object with a title.",
                              exitCode: .usageError)
        }
    }
}
