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

    @Test("A created Contact Card missing a supplied email is an Uncertain Write naming the saved ID")
    func createWithDroppedEmailIsUnverified() throws {
        let service = ContactsService(repository: AlteringCreateRepository { $0.emails = [] })
        let error = try #require(throws: SmithError.self) { try service.create(Self.request) }
        #expect(error.code == "contact_write_unverified")
        #expect(error.retrySafe == false)
        #expect(error.exitCode == .runtimeOrUncertainFailure)
        #expect(error.message.contains("contact-created-1"))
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

    @Test("Dry-run create previews the card without writing or reading back")
    func dryRunCreateIsUnchanged() throws {
        let repository = FixtureContactsRepository()
        let preview = try ContactsService(repository: repository).create(ContactsCreateRequest(
            givenName: "Sample", emails: [ContactsLabeledValue(value: "sample@fixture.example")], dryRun: true
        ))
        #expect(preview.outcome.dryRun == true)
        #expect(preview.results.first?.displayName == "Sample")
        #expect(repository.mutationCount == 0)
    }
}

/// Saves a created card after applying `alter`, like Apple Contacts dropping or rewriting a field.
private struct AlteringCreateRepository: ContactsRepository {
    let base = FixtureContactsRepository()
    let alter: @Sendable (inout ContactsFullCard) -> Void

    init(_ alter: @escaping @Sendable (inout ContactsFullCard) -> Void) { self.alter = alter }

    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] {
        try base.fetchAllContacts(includeNotes: includeNotes)
    }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        try base.fetchContact(id: id, includeNotes: includeNotes)
    }
    func createContact(_ card: ContactsFullCard) throws -> String {
        var saved = card
        alter(&saved)
        return try base.createContact(saved)
    }
    func updateContact(_ card: ContactsFullCard) throws { try base.updateContact(card) }
    func deleteContact(id: String) throws { try base.deleteContact(id: id) }
}
