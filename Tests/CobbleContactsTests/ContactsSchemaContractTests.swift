import CobbleContacts
import SmithCore
import SmithTestSupport
import Testing

struct ContactsSchemaContractTests {
    @Test func contactGetMatchesEmittedSchema() async throws {
        let contacts = FixtureContactsRepository(cards: [
            ContactsFullCard(
                id: "card-1", displayName: "Sample Person", givenName: "Sample", familyName: "Person",
                phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188")],
                emails: [ContactsLabeledValue(label: "work", value: "sample@fixture.example")]
            )
        ])
        let output = try ContactsService(repository: contacts).get(id: "card-1")
        let envelope = SmithEnvelope(meta: output.meta, results: output.results)
        let response = try SmithJSON.encodeToString(envelope, full: true)
        let violations = try await JSONSchemaChecker.violations(response: response, command: ["contacts", "get"])
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }
}
