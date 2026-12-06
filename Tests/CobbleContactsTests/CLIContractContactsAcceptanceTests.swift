import CobbleContacts
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Contacts Acceptance (S-13, S-14)")
struct CLIContractContactsAcceptanceTests {
    @Test("S-13 & S-14: contacts find summary omits redundant fields; --view full and get restore them")
    func contactsFindSummaryFullAndGetContracts() async throws {
        let service = Self.makeService()
        let summaryOpts = ContactsFindOptions(limit: 1, view: .summary)
        let summaryRendered = try service.find(query: "Alex", options: summaryOpts).renderOutcomePage()
        #expect(summaryRendered.exitCode == 0 && summaryRendered.stderr.isEmpty)
        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
        )
        #expect(summaryRoot["meta"] == nil && summaryRoot["truncated"] == nil)
        #expect(summaryRoot["total"] as? Int == 2 && summaryRoot["nextCursor"] is String)

        let summaryCard = try #require((summaryRoot["results"] as? [[String: Any]])?.first)
        #expect(summaryCard["givenName"] == nil && summaryCard["familyName"] == nil)
        let summaryPhones = try #require(summaryCard["phones"] as? [[String: Any]])
        #expect(summaryPhones[0]["value"] == nil && summaryPhones[0]["normalized"] as? String == "+14155550188")

        let summaryString = String(data: summaryRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: summaryString, command: ["contacts", "find"], view: .summary
        ).isEmpty)

        let fullOpts = ContactsFindOptions(view: .full)
        let fullRendered = try service.find(query: "Rivera", options: fullOpts).renderOutcomePage()
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any])
        let fullCard = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect(fullCard["givenName"] as? String == "Alex" && fullCard["familyName"] as? String == "Rivera")
        let fullPhones = try #require(fullCard["phones"] as? [[String: Any]])
        #expect(fullPhones[1]["value"] as? String == "(415) 555-0199")
        let fullString = String(data: fullRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: fullString, command: ["contacts", "find"], view: .full
        ).isEmpty)

        let getRendered = try (service.get(id: "card-equal")).renderOutcomePage()
        let getString = String(data: getRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(response: getString, command: ["contacts", "get"]).isEmpty)
    }

    @Test("S-13: contacts duplicates reports cardsScanned; update/delete keep scoped changedFields and deleted")
    func contactsDuplicatesAndWriteReceiptScopedKeys() throws {
        let service = Self.makeService()
        let dupRendered = try (service.duplicates()).renderOutcomePage()
        let dupRoot = try #require(try JSONSerialization.jsonObject(with: dupRendered.stdout) as? [String: Any])
        #expect(dupRoot["cardsScanned"] as? Int == 2)

        let noChange = try (service.update(ContactsUpdateRequest(id: "card-equal", dryRun: true))).renderOutcomePage()
        let updateRoot = try #require(try JSONSerialization.jsonObject(with: noChange.stdout) as? [String: Any])
        let updateItem = try #require((updateRoot["results"] as? [[String: Any]])?.first)
        #expect((updateItem["changedFields"] as? [String])?.isEmpty == true)

        let deletePreview = try (service.delete(id: "card-dup", dryRun: true)).renderOutcomePage()
        let deleteRoot = try #require(try JSONSerialization.jsonObject(with: deletePreview.stdout) as? [String: Any])
        let deleteItem = try #require((deleteRoot["results"] as? [[String: Any]])?.first)
        #expect(deleteItem["deleted"] as? Bool == false)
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
