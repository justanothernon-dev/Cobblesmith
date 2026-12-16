import SmithTestSupport
import Foundation
import CobbleContacts
import SmithCore
import SmithIdentity
import Testing

@Suite("Contacts service")
struct ContactsUnitTests {
    @Test func formattedAndRegionlessPhonesSearchAndRemoveTheSameHandle() throws {
        let repository = FixtureContactsRepository(cards: [
            ContactsFullCard(id: "card-1", displayName: "Fixture Card", givenName: "Fixture", phones: [
                ContactsLabeledPhone(label: "work", value: "202.555.0148", normalized: ""),
                ContactsLabeledPhone(label: "home", value: "+1 202 555 0149", normalized: "")
            ])
        ])
        let service = ContactsService(repository: repository)
        #expect(try service.list(query: "+1 (202) 555-0148").results.map(\.id) == ["card-1"])
        #expect(try service.list(query: "5550148").results.map(\.id) == ["card-1"])
        let result = try service.update(ContactsUpdateRequest(id: "card-1", removePhones: ["2025550148"]))
        #expect(result.results.first?.changedFields == ["phones"])
        #expect(result.results.first?.after.phones.map(\.normalized) == ["+12025550149"])
    }

    @Test func duplicatePreflightCoalescesNormalizedHandlesOnTheSameCard() throws {
        let repository = FixtureContactsRepository(cards: [
            ContactsFullCard(id: "card-1", displayName: "Fixture Card", emails: [
                ContactsLabeledValue(value: " TEAM@fixture.example "),
                ContactsLabeledValue(value: "team@fixture.example")
            ])
        ])
        let service = ContactsService(repository: repository)
        #expect(try service.duplicates().results.isEmpty)
        let request = ContactsCreateRequest(organizationName: "Sample Org", emails: [
            ContactsLabeledValue(value: " Team@Fixture.Example ")
        ])
        let error = #expect(throws: SmithError.self) { try service.create(request) }
        #expect(error?.code == "duplicate_contact")
        #expect(error?.exitCode == .permissionOrGuardBlocked)
        #expect(error?.candidates?.first?.handles == ["team@fixture.example"])
        #expect(repository.mutationCount == 0)
    }

    @Test func pagingUsesAStableIdentifierTieBreakerAndRejectsMismatchedQueries() throws {
        let service = ContactsService(repository: FixtureContactsRepository(cards: [
            ContactsFullCard(id: "card-b", displayName: "Fixture"),
            ContactsFullCard(id: "card-a", displayName: "fixture")
        ]))
        let first = try service.list(query: "Fixture", options: ContactsListOptions(limit: 1))
        #expect(first.results.map(\.id) == ["card-a"])
        let cursor = try #require(first.outcome.nextCursor)
        let second = try service.list(query: "fixture", options: ContactsListOptions(limit: 1, cursor: cursor))
        #expect(second.results.map(\.id) == ["card-b"])
        #expect(second.outcome.nextCursor == nil)
        let error = #expect(throws: SmithError.self) {
            try service.list(query: "different", options: ContactsListOptions(cursor: cursor))
        }
        #expect(error?.exitCode == .usageError)
    }

    @Test func invalidBirthdayAndEmptyUpdateNeverMutate() throws {
        let repository = FixtureContactsRepository(cards: [
            ContactsFullCard(id: "card-1", displayName: "Fixture", givenName: "Fixture")
        ])
        let service = ContactsService(repository: repository)
        let empty = #expect(throws: SmithError.self) { try service.update(ContactsUpdateRequest(id: "card-1")) }
        #expect(empty?.code == "usage_error" && empty?.exitCode == .usageError)
        #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-1", birthday: "2025-02-29"))
        }
        #expect(repository.mutationCount == 0)
        let saved = try service.update(ContactsUpdateRequest(id: "card-1", birthday: "--02-29"))
        #expect(saved.results.first?.after.birthday == "--02-29")
        #expect(repository.mutationCount == 1)
    }

    @Test("MCSM-11: whitespace-only create names fail with usage_error before any save")
    func whitespaceOnlyCreateIsUsageError() throws {
        let repository = FixtureContactsRepository()
        let service = ContactsService(repository: repository)
        let error = #expect(throws: SmithError.self) {
            try service.create(ContactsCreateRequest(
                givenName: "  ", familyName: "\n", nickname: "", organizationName: " "
            ))
        }
        #expect(error?.code == "usage_error" && error?.exitCode == .usageError)
        #expect(repository.mutationCount == 0)
    }

    @Test("MCSM-12: supplied values matching the card exit 0 with no save, readback, or cache invalidation")
    func identicalUpdateIsANoOp() throws {
        let store = FixtureContactStore(status: .granted, cards: [])
        let resolver = ContactResolver(store: store)
        let before = ContactsFullCard(id: "card-1", displayName: "Fixture Person", givenName: "Fixture",
                                      familyName: "Person", organizationName: "Sample Org")
        let repository = FixtureContactsRepository(cards: [before])
        let service = ContactsService(repository: repository, contactResolver: resolver)
        _ = try resolver.allCards()

        let page = try service.update(ContactsUpdateRequest(id: "card-1", organizationName: "Sample Org"))
        let receipt = try #require(page.results.first)
        #expect(page.resolvedExitCode == .success)
        #expect(receipt.changedFields.isEmpty && receipt.after == receipt.before)
        #expect(repository.mutationCount == 0)
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 1)
    }

    @Test("update --clear clears scalar fields and birthday, rejects conflicting set+clear, and rejects empty birthday")
    func updateClearFieldsAndConflictChecks() throws {
        let initial = ContactsFullCard(
            id: "card-1", displayName: "Fixture Person", givenName: "Fixture", familyName: "Person",
            nickname: "Fix", organizationName: "Sample Org", jobTitle: "Engineer", birthday: "1990-05-14"
        )
        let repository = FixtureContactsRepository(cards: [initial])
        let service = ContactsService(repository: repository)

        let conflict = #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(
                id: "card-1", organizationName: "New Org", clear: [.organization]
            ))
        }
        #expect(conflict?.code == "usage_error" && conflict?.exitCode == .usageError)

        let emptyBirthday = #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-1", birthday: ""))
        }
        #expect(emptyBirthday?.code == "usage_error" && emptyBirthday?.exitCode == .usageError)
        #expect(repository.mutationCount == 0)

        let cleared = try service.update(ContactsUpdateRequest(
            id: "card-1", clear: [.nickname, .organization, .jobTitle, .birthday]
        ))
        let receipt = try #require(cleared.results.first)
        #expect(receipt.changedFields == ["nickname", "organizationName", "jobTitle", "birthday"])
        #expect(receipt.after.nickname.isEmpty && receipt.after.organizationName.isEmpty)
        #expect(receipt.after.jobTitle.isEmpty && receipt.after.birthday == nil)
        #expect(repository.mutationCount == 1)

        let repeatClear = try service.update(ContactsUpdateRequest(id: "card-1", clear: [.birthday]))
        #expect(repeatClear.results.first?.changedFields.isEmpty == true)
        #expect(repository.mutationCount == 1)

        // Empty or whitespace-only scalar updates fail with usage_error hinting --clear <field>.
        let emptyScalars: [(ContactsUpdateRequest, String)] = [
            (ContactsUpdateRequest(id: "card-1", givenName: ""), "--clear given-name"),
            (ContactsUpdateRequest(id: "card-1", familyName: "   "), "--clear family-name"),
            (ContactsUpdateRequest(id: "card-1", nickname: ""), "--clear nickname"),
            (ContactsUpdateRequest(id: "card-1", organizationName: "\t"), "--clear organization"),
            (ContactsUpdateRequest(id: "card-1", jobTitle: " "), "--clear job-title")
        ]
        for (req, expectedHint) in emptyScalars {
            let err = #expect(throws: SmithError.self) { try service.update(req) }
            #expect(err?.code == "usage_error" && err?.exitCode == .usageError)
            #expect(err?.message.contains(expectedHint) == true)
        }

        // Clearing every remaining identity field fails with usage_error, matching create's guard.
        let zeroIdentity = #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-1", clear: [.givenName, .familyName]))
        }
        #expect(zeroIdentity?.code == "usage_error" && zeroIdentity?.exitCode == .usageError)
        #expect(repository.mutationCount == 1)
    }

    @Test func labeledURLsAndPostalAddressesRoundTripThroughAdditiveEdits() throws {
        let site = try ContactsLabeledValue.parse("https://fixture.example:8443/path", allowingURL: true)
        let workSite = try ContactsLabeledValue.parse("work:https://new.fixture.example", allowingURL: true)
        let address = try ContactsPostalAddress.parse("home:10 Sample Lane|Example City|EX|12345|US")
        let workAddress = try ContactsPostalAddress.parse("work:20 Sample Lane|Example City")
        #expect(site.label == nil)
        #expect(site.value == "https://fixture.example:8443/path")
        #expect(workSite.label == "work")
        #expect(address.postalCode == "12345")
        let repository = FixtureContactsRepository(cards: [
            ContactsFullCard(id: "card-1", displayName: "Fixture", givenName: "Fixture",
                             addresses: [address], urls: [site])
        ])
        let service = ContactsService(repository: repository)
        let extended = try service.update(ContactsUpdateRequest(
            id: "card-1", addURLs: [workSite], addAddresses: [workAddress]
        ))
        #expect(extended.results.first?.after.urls == [site, workSite])
        #expect(extended.results.first?.after.addresses == [address, workAddress])
        let trimmed = try service.update(ContactsUpdateRequest(
            id: "card-1", removeURLs: ["WORK:\(workSite.value)"], removeAddresses: ["WORK:20 SAMPLE LANE"]
        ))
        #expect(trimmed.results.first?.after.urls == [site])
        #expect(trimmed.results.first?.after.addresses == [address])
    }

    @Test func compactPagesKeepMeaningfulFalseAndOmitUnavailableFields() throws {
        let repository = FixtureContactsRepository(cards: [
            ContactsFullCard(
                id: "card-1", displayName: "Fixture", givenName: "Fixture", note: "Restricted fixture note"
            )
        ])
        let service = ContactsService(repository: repository)
        let page = try SmithRenderer.renderList(service.list(query: "Fixture"))
        #expect(String(data: page.stdout, encoding: .utf8) == """
        {"total":1,"results":[
        {"displayName":"Fixture","id":"card-1"}
        ]}

        """)
        #expect(page.exitCode == 0 && page.stderr.isEmpty)

        let card = try service.get(id: "card-1")
        let item = try #require(card.results.first)
        let cardJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any]
        #expect(cardJSON?["id"] as? String == "card-1" && cardJSON?["displayName"] as? String == "Fixture")
        #expect(cardJSON?["note"] == nil && cardJSON?["addresses"] == nil)
        _ = try service.update(ContactsUpdateRequest(id: "card-1", jobTitle: "Sample role"))
        #expect(repository.allCards.first?.note == "Restricted fixture note")

        let deleted = try SmithRenderer.renderList(service.delete(id: "card-1"))
        #expect(String(data: deleted.stdout, encoding: .utf8) == """
        {"results":[
        {"card":{"displayName":"Fixture","givenName":"Fixture","id":"card-1","jobTitle":"Sample role"},\
        "deleted":true,"displayName":"Fixture","id":"card-1"}
        ]}

        """)
        #expect(repository.allCards.isEmpty)
    }

    @Test("MCSM-12: only a failed post-save readback makes a create or update an Uncertain Write")
    func acceptedWritesWithFailedReadbackAreUncertain() throws {
        let service = ContactsService(repository: MissingWriteReadbackRepository())
        let create = #expect(throws: SmithError.self) {
            try service.create(ContactsCreateRequest(organizationName: "Sample Org"))
        }
        let update = #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-1", jobTitle: "Sample role"))
        }
        for error in [create, update] {
            #expect(error?.code == "contact_write_unverified")
            #expect(error?.exitCode == .runtimeOrUncertainFailure)
            #expect(error?.retrySafe == false)
        }
        let missing = #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-absent", jobTitle: "Sample role"))
        }
        #expect(missing?.code == "contact_not_found")
    }

    @Test("MCSM-12: delete needs no confirmation flag and returns the readable pre-delete card")
    func deleteReturnsPreDeleteSnapshot() throws {
        let card = ContactsFullCard(
            id: "card-1", displayName: "Fixture Person", givenName: "Fixture", familyName: "Person",
            emails: [ContactsLabeledValue(label: "work", value: "fixture@example.invalid")]
        )
        let repository = FixtureContactsRepository(cards: [card])
        let receipt = try #require(try ContactsService(repository: repository).delete(id: "card-1").results.first)
        #expect(receipt.deleted && receipt.id == "card-1" && receipt.displayName == "Fixture Person")
        #expect(receipt.card == card)
        #expect(repository.allCards.isEmpty && repository.mutationCount == 1)
    }
}

/// Accepts every write but reads back nothing for created or updated cards.
private final class MissingWriteReadbackRepository: ContactsRepository, @unchecked Sendable {
    private let card = ContactsFullCard(id: "card-1", displayName: "Fixture", givenName: "Fixture")
    private var updated = false

    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchHandleCards() throws -> [ContactsCompactCard] { [] }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        id == card.id && !updated ? card : nil
    }
    func createContact(_ card: ContactsFullCard) throws -> String { "card-2" }
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws { updated = true }
    func deleteContact(id: String) throws {}
}
