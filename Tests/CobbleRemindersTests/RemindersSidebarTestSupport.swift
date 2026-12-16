import CobbleReminders
import SmithCore

/// Typed views over `cobble reminders sidebar` rows, so read tests can assert one container kind at a time.
extension RemindersReadService {
    func sidebarLists(includeAll: Bool = false) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
        try rows(.lists, allLists: includeAll) { if case let .list(row) = $0 { row } else { nil } }
    }

    func sidebarGroups() throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
        try rows(.groups) { if case let .group(row) = $0 { row } else { nil } }
    }

    func sidebarSmartLists() throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
        try rows(.smartLists) { if case let .smartList(row) = $0 { row } else { nil } }
    }

    func sidebarTemplates() throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
        try rows(.templates) { if case let .template(row) = $0 { row } else { nil } }
    }

    private func rows<Item>(
        _ kind: ReminderSidebarKind, allLists: Bool = false, _ pick: (ReminderSidebarRow) -> Item?
    ) throws -> SmithPage<RemindersOutcomeExtras, Item> {
        let page = try sidebar(kinds: [kind], allLists: allLists)
        return SmithPage(outcome: page.outcome, extras: page.extras, results: page.results.compactMap(pick))
    }
}
