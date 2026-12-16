import CobbleContacts
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Contacts Acceptance (S-13, S-14)")
struct CLIContractContactsAcceptanceTests {
    @Test("S-13 & S-14: contacts list returns compact cards with single-value phones; get returns full card")
    func contactsListAndGetContracts() async throws {
        let service = Self.makeService()
        let listOpts = ContactsListOptions(limit: 1)
        let listRendered = try service.list(query: "Alex", options: listOpts).renderOutcomePage()
        #expect(listRendered.exitCode == 0 && listRendered.stderr.isEmpty)
        let listRoot = try #require(
            try JSONSerialization.jsonObject(with: listRendered.stdout) as? [String: Any]
        )
        #expect(listRoot["meta"] == nil && listRoot["truncated"] == nil)
        #expect(listRoot["total"] as? Int == 2 && listRoot["nextCursor"] is String)

        let listCard = try #require((listRoot["results"] as? [[String: Any]])?.first)
        #expect(listCard["givenName"] == nil && listCard["familyName"] == nil)
        let listPhones = try #require(listCard["phones"] as? [[String: Any]])
        #expect(listPhones[0]["value"] as? String == "+14155550188" && listPhones[0]["normalized"] == nil)

        let allRendered = try service.list().renderOutcomePage()
        let allRoot = try #require(try JSONSerialization.jsonObject(with: allRendered.stdout) as? [String: Any])
        #expect(allRoot["total"] as? Int == 2)

        let getRendered = try (service.get(id: "card-equal")).renderOutcomePage()
        let getRoot = try #require(try JSONSerialization.jsonObject(with: getRendered.stdout) as? [String: Any])
        let fullCard = try #require((getRoot["results"] as? [[String: Any]])?.first)
        #expect(fullCard["givenName"] as? String == "Alex" && fullCard["familyName"] as? String == "Rivera")
        let fullPhones = try #require(fullCard["phones"] as? [[String: Any]])
        #expect(fullPhones[0]["value"] as? String == "+14155550188" && fullPhones[0]["normalized"] == nil)
        #expect(fullPhones[1]["value"] as? String == "+14155550199" && fullPhones[1]["normalized"] == nil)
    }

    @Test("S-13: contacts duplicates reports cardsScanned; update/delete keep scoped changedFields and deleted")
    func contactsDuplicatesAndWriteReceiptScopedKeys() throws {
        let service = Self.makeService()
        let dupRendered = try (service.duplicates()).renderOutcomePage()
        let dupRoot = try #require(try JSONSerialization.jsonObject(with: dupRendered.stdout) as? [String: Any])
        #expect(dupRoot["cardsScanned"] as? Int == 2)

        let noChange = try (service.update(ContactsUpdateRequest(id: "card-equal", nickname: "Lex")))
            .renderOutcomePage()
        let updateRoot = try #require(try JSONSerialization.jsonObject(with: noChange.stdout) as? [String: Any])
        let updateItem = try #require((updateRoot["results"] as? [[String: Any]])?.first)
        #expect((updateItem["changedFields"] as? [String])?.isEmpty == true)

        let deleted = try (service.delete(id: "card-dup")).renderOutcomePage()
        let deleteRoot = try #require(try JSONSerialization.jsonObject(with: deleted.stdout) as? [String: Any])
        #expect(deleteRoot["dryRun"] == nil)
        let deleteItem = try #require((deleteRoot["results"] as? [[String: Any]])?.first)
        #expect(deleteItem["deleted"] as? Bool == true)
        #expect((deleteItem["card"] as? [String: Any])?["familyName"] as? String == "Duplicate")
    }

    private static func makeService() -> ContactsService {
        let cards = [
            ContactsFullCard(
                id: "card-equal", displayName: "Alex Rivera", givenName: "Alex", familyName: "Rivera",
                nickname: "Lex", organizationName: "Northwind",
                phones: [
                    ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188"),
                    ContactsLabeledPhone(label: "work", value: "(415) 555-0199", normalized: "+14155550199")
                ],
                emails: [ContactsLabeledValue(label: "work", value: "alex@northwind.example")]
            ),
            ContactsFullCard(
                id: "card-dup", displayName: "Alex Duplicate", givenName: "Alex", familyName: "Duplicate",
                phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188")]
            )
        ]
        return ContactsService(repository: FixtureContactsRepository(cards: cards))
    }
}
