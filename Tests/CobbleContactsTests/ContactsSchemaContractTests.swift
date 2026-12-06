import CobbleContacts
import Foundation
import SmithCore
import SmithTestSupport
import Testing

struct ContactsSchemaContractTests {
    @Test(arguments: OutputView.allCases)
    func contactGetMatchesEmittedSchema(view: OutputView) async throws {
        let service = Self.service()
        let output = try SmithRenderer.renderList(service.get(id: "card-1", view: view))
        let response = try #require(String(data: output.stdout, encoding: .utf8))
        let violations = try await JSONSchemaChecker.violations(response: response, command: ["contacts", "get"],
                                                                 view: view)
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")

        let root = try #require(try JSONSerialization.jsonObject(with: output.stdout) as? [String: Any])
        let card = try #require((root["results"] as? [[String: Any]])?.first)
        if view == .full {
            #expect(card["givenName"] as? String == "Sample")
            #expect(card["middleName"] == nil && card["urls"] == nil && card["note"] == nil)
            let address = try #require((card["addresses"] as? [[String: String]])?.first)
            #expect(address == ["city": "Example City"])
        } else {
            #expect(Set(card.keys) == ["id", "displayName", "phones", "emails"])
        }
    }

    @Test func findDropsOnlyRedundantRawPhoneTextInSummary() throws {
        let service = Self.service()
        let summary = try #require(try service.find(query: "Sample").results.first)
        #expect(summary.givenName.isEmpty && summary.familyName.isEmpty)
        #expect(summary.phones.map(\.value) == ["", "(415) 555-0199"])
        let full = try #require(try service.find(query: "Sample", options: .init(view: .full)).results.first)
        #expect(full.phones.map(\.value) == ["+14155550188", "(415) 555-0199"])
    }

    private static func service() -> ContactsService {
        ContactsService(repository: FixtureContactsRepository(hasNotesEntitlement: true, cards: [
            ContactsFullCard(
                id: "card-1", displayName: "Sample Person", givenName: "Sample", familyName: "Person",
                phones: [
                    ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188"),
                    ContactsLabeledPhone(label: "work", value: "(415) 555-0199", normalized: "+14155550199")
                ],
                emails: [ContactsLabeledValue(label: "work", value: "sample@fixture.example")],
                addresses: [ContactsPostalAddress(city: "Example City")], note: ""
            )
        ]))
    }
}
