import SmithTestSupport
import Foundation
@testable import CobbleContacts
import SmithCore
import Testing

@Suite("Contacts create readback verification")
struct ContactsCreateVerificationTests {
    private static let request = ContactsCreateRequest(
        givenName: "Sample", familyName: "Person",
        phones: [ContactsLabeledValue(label: "mobile", value: "+1 202 555 0148")],
        emails: [ContactsLabeledValue(label: "work", value: "sample@fixture.example")]
    )

    @Test("MCSM-12: create returns the post-save readback card as Apple Contacts stored it")
    func createReturnsReadbackCard() throws {
        let service = ContactsService(repository: AlteringCreateRepository { $0.emails = [] })
        let output = try service.create(Self.request)
        #expect(output.results.first?.id == "contact-created-1")
        #expect(output.results.first?.emails.isEmpty == true)
    }

    @Test("MCSM-12: create leaves display-name derivation to the repository")
    func createPassesEmptyDisplayName() throws {
        let service = ContactsService(repository: AlteringCreateRepository { #expect($0.displayName.isEmpty) })
        let output = try service.create(ContactsCreateRequest(nickname: "Sample"))
        #expect(output.results.first?.displayName == "Sample")
    }

    @Test("A system-derived display name difference still verifies the created Contact Card")
    func createIgnoresSystemDerivedDisplayName() throws {
        let service = ContactsService(repository: AlteringCreateRepository { $0.displayName = "Person, Sample" })
        let output = try service.create(Self.request)
        #expect(output.results.first?.id == "contact-created-1")
        #expect(output.results.first?.emails.map(\.value) == ["sample@fixture.example"])
    }

    @Test("An address read back with empty strings for unset sub-fields verifies the created Contact Card")
    func createVerifiesAddressWithEmptyUnsetSubFields() throws {
        let address = ContactsPostalAddress(label: "home", street: "1 Sample Way", city: "Exampleville",
                                            postalCode: "00000", country: "Fixtureland")
        let service = ContactsService(repository: AlteringCreateRepository { card in
            card.addresses = card.addresses.map {
                ContactsPostalAddress(label: $0.label, street: $0.street, city: $0.city, state: $0.state,
                                      postalCode: $0.postalCode, country: $0.country,
                                      isoCountryCode: "", subLocality: "", subAdministrativeArea: "")
            }
        })
        let output = try service.create(ContactsCreateRequest(givenName: "Sample", addresses: [address]))
        #expect(output.results.first?.id == "contact-created-1")
    }

    @Test("Uppercase built-in phone and email labels verify when Contacts reads them back lowercased")
    func createVerifiesUppercaseBuiltInLabels() throws {
        let service = ContactsService(repository: AlteringCreateRepository { card in
            card.phones = card.phones.map {
                ContactsLabeledPhone(label: $0.label?.lowercased(), value: $0.value, normalized: $0.normalized)
            }
            card.emails = card.emails.map { ContactsLabeledValue(label: $0.label?.lowercased(), value: $0.value) }
        })
        let output = try service.create(ContactsCreateRequest(
            givenName: "Sample",
            phones: [ContactsLabeledValue(label: "WORK", value: "+1 202 555 0148")],
            emails: [ContactsLabeledValue(label: "HOME", value: "sample@fixture.example")]
        ))
        #expect(output.results.first?.phones.first?.label == "work")
    }
}

/// Saves a created card after applying `alter`, like Apple Contacts dropping or rewriting a field.
private struct AlteringCreateRepository: ContactsRepository {
    let base = FixtureContactsRepository()
    let alter: @Sendable (inout ContactsFullCard) -> Void

    init(_ alter: @escaping @Sendable (inout ContactsFullCard) -> Void) { self.alter = alter }

    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchHandleCards() throws -> [ContactsCompactCard] { try base.fetchHandleCards() }
    func fetchContact(id: String, includeExtended: Bool, includeNotes: Bool) throws -> ContactsFullCard? {
        try base.fetchContact(id: id, includeExtended: includeExtended, includeNotes: includeNotes)
    }
    func createContact(_ card: ContactsFullCard) throws -> String {
        var saved = card
        alter(&saved)
        return try base.createContact(saved)
    }
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws {
        try base.updateContact(card, replacing: previous)
    }
    func deleteContact(id: String) throws { try base.deleteContact(id: id) }
}
