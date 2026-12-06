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
            ContactsFullCard(id: "card-1", displayName: "Fixture Card", phones: [
                ContactsLabeledPhone(label: "work", value: "202.555.0148", normalized: ""),
                ContactsLabeledPhone(label: "home", value: "+1 202 555 0149", normalized: "")
            ])
        ])
        let service = ContactsService(repository: repository)
        #expect(try service.find(query: "+1 (202) 555-0148").results.map(\.id) == ["card-1"])
        #expect(try service.find(query: "5550148").results.map(\.id) == ["card-1"])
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
        ], dryRun: true)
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
        let first = try service.find(query: "Fixture", options: ContactsFindOptions(limit: 1))
        #expect(first.results.map(\.id) == ["card-a"])
        let cursor = try #require(first.outcome.nextCursor)
        let second = try service.find(query: "fixture", options: ContactsFindOptions(limit: 1, cursor: cursor))
        #expect(second.results.map(\.id) == ["card-b"])
        #expect(second.outcome.nextCursor == nil)
        let error = #expect(throws: SmithError.self) {
            try service.find(query: "different", options: ContactsFindOptions(cursor: cursor))
        }
        #expect(error?.exitCode == .usageError)
    }

    @Test func invalidBirthdayAndEmptyUpdateNeverMutate() throws {
        let repository = FixtureContactsRepository(cards: [ContactsFullCard(id: "card-1", displayName: "Fixture")])
        let service = ContactsService(repository: repository)
        #expect(throws: SmithError.self) { try service.update(ContactsUpdateRequest(id: "card-1")) }
        #expect(throws: SmithError.self) {
            try service.update(ContactsUpdateRequest(id: "card-1", birthday: "2025-02-29", dryRun: true))
        }
        let preview = try service.update(ContactsUpdateRequest(id: "card-1", birthday: "--02-29", dryRun: true))
        #expect(preview.results.first?.after.birthday == "--02-29")
        #expect(repository.mutationCount == 0)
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
            ContactsFullCard(id: "card-1", displayName: "Fixture", addresses: [address], urls: [site])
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
            ContactsFullCard(id: "card-1", displayName: "Fixture", note: "Restricted fixture note")
        ])
        let service = ContactsService(repository: repository)
        let page = try SmithRenderer.renderList(service.find(query: "Fixture"))
        #expect(String(data: page.stdout, encoding: .utf8) == """
        {"total":1,"results":[
        {"displayName":"Fixture","id":"card-1"}
        ]}

        """)
        #expect(page.exitCode == 0 && page.stderr.isEmpty)

        let card = try service.get(id: "card-1")
        let item = try #require(card.results.first)
        let cardJSON = try JSONEncoder().encode(item)
        let decoded = try JSONDecoder().decode(ContactsFullCard.self, from: cardJSON)
        #expect(decoded == item)
        #expect(decoded.note == nil && decoded.addresses.isEmpty)
        _ = try service.update(ContactsUpdateRequest(id: "card-1", jobTitle: "Sample role"))
        #expect(repository.allCards.first?.note == "Restricted fixture note")

        let preview = try SmithRenderer.renderList(service.delete(id: "card-1", dryRun: true))
        #expect(String(data: preview.stdout, encoding: .utf8) == """
        {"dryRun":true,"results":[
        {"deleted":false,"displayName":"Fixture","id":"card-1"}
        ]}

        """)
    }

    @Test func acceptedWritesWithFailedReadbackAreUncertain() throws {
        let service = ContactsService(repository: MissingWriteReadbackRepository())
        let create = #expect(throws: SmithError.self) {
            try service.create(ContactsCreateRequest(organizationName: "Sample Org"))
        }
        let delete = #expect(throws: SmithError.self) { try service.delete(id: "card-1") }
        for error in [create, delete] {
            #expect(error?.code == "contact_write_unverified")
            #expect(error?.exitCode == .runtimeOrUncertainFailure)
            #expect(error?.retrySafe == false)
        }
    }
}

private struct MissingWriteReadbackRepository: ContactsRepository {
    private let card = ContactsFullCard(id: "card-1", displayName: "Fixture")

    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] { [card] }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? { id == card.id ? card : nil }
    func createContact(_ card: ContactsFullCard) throws -> String { "card-2" }
    func updateContact(_ card: ContactsFullCard) throws {}
    func deleteContact(id: String) throws {}
}
