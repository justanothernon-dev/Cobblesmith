import SmithTestSupport
import Contacts
import Foundation
@testable import CobbleContacts
import SmithCore
import SmithIdentity
import Testing

@Suite("Contacts edge cases")
struct ContactsEdgeCaseTests {
    @Test func compactEnumerationDefersPhoneNormalization() {
        let native = CNMutableContact()
        native.organizationName = "Fixture"
        native.phoneNumbers = [CNLabeledValue(label: CNLabelWork, value: CNPhoneNumber(stringValue: "202.555.0101"))]
        let repository = LiveContactsRepository()
        let compact = repository.compactCard(native)
        let full = repository.fullCard(native, groups: [], includeNotes: false)
        #expect(compact.phones.map(\.value) == ["202.555.0101"])
        #expect(compact.phones.map(\.normalized) == [""])
        #expect(full.phones.map(\.normalized) == ["+12025550101"])
    }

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
        } catch let error as SmithError {
            #expect(error.code == "contact_write_unverified")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)

            let rendered = PermissionHostOneShotResult(error: error)
            let json = try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any]
            let payload = json?["error"] as? [String: Any]
            #expect(payload?["retrySafe"] as? Bool == false)
        }
    }

    @Test func deleteVerifiesExistenceAfterSaving() throws {
        let card = ContactsFullCard(id: "fixture", displayName: "Fixture")
        let dryRunRepo = StaleUpdateRepository(card: card, exists: true)
        let dryRun = try ContactsService(repository: dryRunRepo).delete(id: card.id, dryRun: true)
        #expect(dryRun.results.first?.deleted == false)
        #expect(dryRunRepo.operations.isEmpty)

        for exists in [false, true, nil] {
            let repository = StaleUpdateRepository(card: card, exists: exists)
            let service = ContactsService(repository: repository)
            if exists == false {
                #expect(try service.delete(id: card.id).results.first?.deleted == true)
            } else {
                let error = #expect(throws: SmithError.self) { try service.delete(id: card.id) }
                #expect(error?.code == "contact_write_unverified")
                #expect(error?.retrySafe == false)
            }
            #expect(repository.operations == ["delete:\(card.id)", "exists:\(card.id)"])
        }
    }

    @Test("find validates --limit and --cursor even when --all is set")
    func findAllStillValidatesLimitAndCursor() {
        let service = ContactsService(repository: FixtureContactsRepository(cards: []))
        #expect(throws: SmithError.self) {
            _ = try service.find(query: "a", options: ContactsFindOptions(limit: 0, all: true))
        }
        #expect(throws: SmithError.self) {
            _ = try service.find(query: "a", options: ContactsFindOptions(cursor: "not-base64", all: true))
        }
    }
}

private final class StaleUpdateRepository: ContactsRepository, @unchecked Sendable {
    private let card: ContactsFullCard
    private let exists: Bool?
    private(set) var operations: [String] = []

    init(card: ContactsFullCard, exists: Bool? = true) {
        self.card = card
        self.exists = exists
    }

    func contactExists(id: String) throws -> Bool {
        operations.append("exists:\(id)")
        guard let exists else { throw CocoaError(.fileReadUnknown) }
        return exists
    }
    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] { [card] }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? { id == card.id ? card : nil }
    func createContact(_ card: ContactsFullCard) throws -> String { card.id }
    func updateContact(_ card: ContactsFullCard) throws {}
    func deleteContact(id: String) throws {
        operations.append("delete:\(id)")
    }
}
