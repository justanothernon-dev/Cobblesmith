import Foundation
import GrannyContacts
import GrannyCore
import Testing

@Suite("Contacts Review Regression Fixes")
struct ContactsReviewFixesUnitTests {
    @Test("find matches email substrings including domains and local parts case-insensitively")
    func findMatchesEmailSubstrings() throws {
        let card = ContactsFullCard(
            id: "c-email",
            displayName: "Pat Taylor",
            emails: [ContactsLabeledValue(label: "work", value: "p.taylor@HarborLabs.example")]
        )
        let service = ContactsService(repository: FixtureContactsRepository(cards: [card]))

        #expect(try service.find(query: "@harborlabs.example").results.map(\.id) == ["c-email"])
        #expect(try service.find(query: "p.taylor").results.map(\.id) == ["c-email"])
        #expect(try service.find(query: "harborlabs").results.map(\.id) == ["c-email"])
    }

    @Test("update rejects stale readback with contact_write_unverified and preserves retrySafe false in CLI JSON")
    func staleUpdateReadbackFailsAsUnverifiedWrite() throws {
        let initial = ContactsFullCard(
            id: "c-stale",
            displayName: "Dana Park",
            givenName: "Dana",
            familyName: "Park",
            organizationName: "Old Corp"
        )
        let service = ContactsService(repository: StaleUpdateRepository(card: initial))
        do {
            _ = try service.update(ContactsUpdateRequest(id: "c-stale", organizationName: "New Corp"))
            Issue.record("Expected contact_write_unverified on stale update readback")
        } catch let error as GrannyError {
            #expect(error.code == "contact_write_unverified")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)

            let rendered = PermissionHostOneShotResult(error: error)
            let json = try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any]
            let payload = json?["error"] as? [String: Any]
            #expect(payload?["retrySafe"] as? Bool == false)
        }
    }

    @Test("find validates --limit and --cursor even when --all is set")
    func findAllStillValidatesLimitAndCursor() {
        let service = ContactsService(repository: FixtureContactsRepository(cards: []))
        #expect(throws: GrannyError.self) {
            _ = try service.find(query: "a", options: ContactsFindOptions(limit: 0, all: true))
        }
        #expect(throws: GrannyError.self) {
            _ = try service.find(query: "a", options: ContactsFindOptions(cursor: "not-base64", all: true))
        }
    }
}

private final class StaleUpdateRepository: ContactsRepository, @unchecked Sendable {
    private let card: ContactsFullCard
    init(card: ContactsFullCard) { self.card = card }
    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] { [card] }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? { id == card.id ? card : nil }
    func createContact(_ card: ContactsFullCard) throws -> String { card.id }
    func updateContact(_ card: ContactsFullCard) throws {}
    func deleteContact(id: String) throws {}
}
