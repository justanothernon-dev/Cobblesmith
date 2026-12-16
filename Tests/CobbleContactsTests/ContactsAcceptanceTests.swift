import Foundation
import CobbleContacts
import SmithCore
import SmithTestSupport
import Testing

@Suite("Contacts Full Read, Duplicate, and Write Acceptance")
struct ContactsAcceptanceTests {
    @Test("Contacts fails non-blocking with structured error when Contacts permission is absent")
    func permissionRefusalIsNonBlocking() {
        let service = ContactsService(repository: FixtureContactsRepository(status: .denied))
        do {
            _ = try service.list(query: "Alex")
            Issue.record("Expected contacts_permission_required")
        } catch let err as SmithError {
            #expect(err.code == "contacts_permission_required")
            #expect(err.exitCode == .permissionOrGuardBlocked)
            #expect(err.missingPermission == "contacts")
            #expect(err.remediation?.contains("cobble authorize") == true)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("list supports optional --query, multi-field and phone-digit matching, pagination, cursor, and --all")
    func listMultiFieldNormalizedDigitsAndPagination() throws {
        let service = ContactsService(repository: FixtureContactsRepository(cards: ContactsFixtures.bulkPlusAlex()))

        let unfiltered = try service.list(options: ContactsListOptions(all: true))
        #expect(unfiltered.results.count == 31)
        #expect(unfiltered.outcome.total == 31)

        #expect(try service.list(query: "northwind").results.map(\.id) == ["card-alex"])
        #expect(try service.list(query: "5550199").results.map(\.id) == ["card-alex"])
        #expect(try service.list(query: "al").results.contains(where: { $0.id == "card-alex" }))
        #expect(try service.list(query: "alex.rivera@northwind.test").results.map(\.id) == ["card-alex"])

        let page1 = try service.list(query: "Example")
        #expect(page1.results.count == 25)
        #expect(page1.outcome.total == 30)
        let cursor = try #require(page1.outcome.nextCursor)

        let page2 = try service.list(query: "Example", options: ContactsListOptions(cursor: cursor))
        #expect(page2.results.count == 5)
        #expect(page2.outcome.total == 30)
        #expect(page2.outcome.nextCursor == nil)

        let allOut = try service.list(query: "Example", options: ContactsListOptions(all: true))
        #expect(allOut.results.count == 30)
        #expect(allOut.outcome.nextCursor == nil)
    }

    @Test("get returns full Contact Card with E.164 phones and omits note cleanly without restricted entitlement")
    func getFullCardAndNotesEntitlementGating() throws {
        let card = ContactsFixtures.fullCard()
        let unentitledRepo = FixtureContactsRepository(hasNotesEntitlement: false, cards: [card])
        let unentitledOut = try ContactsService(repository: unentitledRepo).get(id: "card-full")
        let fetched = try #require(unentitledOut.results.first)
        #expect(fetched.phones.first?.normalized == "+12125550142")
        #expect(fetched.addresses.first?.city == "Boston")
        #expect(fetched.groups == ["Engineering"])
        #expect(fetched.note == nil)

        let entitledRepo = FixtureContactsRepository(hasNotesEntitlement: true, cards: [card])
        let entitledService = ContactsService(repository: entitledRepo)
        let entitledNote = try entitledService.get(id: "card-full").results.first?.note
        #expect(entitledNote == "Private note that requires restricted entitlement")
    }

    @Test("duplicates groups cards sharing normalized phone or email Handle and reports cardsScanned")
    func duplicatesGroupsSharedHandles() throws {
        let out = try ContactsService(
            repository: FixtureContactsRepository(cards: ContactsFixtures.duplicateCards())
        ).duplicates()
        #expect(out.extras.cardsScanned == 4)
        #expect(out.results.count == 2)
        #expect(out.results.contains {
            $0.kind == "phone" && $0.handle == "+14155550111" && $0.contacts.count == 2
        })
        #expect(out.results.contains {
            $0.kind == "email" && $0.handle == "casey@example.com" && $0.contacts.count == 2
        })
    }

    @Test("create runs duplicate-handle preflight and honors --allow-duplicate")
    func createDuplicatePreflightAndAllowDuplicate() throws {
        let existing = ContactsFullCard(
            id: "c-existing",
            displayName: "Morgan Lee",
            phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188")],
            emails: [ContactsLabeledValue(label: "work", value: "morgan@example.com")]
        )
        let repo = FixtureContactsRepository(hasNotesEntitlement: false, cards: [existing])
        let service = ContactsService(repository: repo)

        do {
            _ = try service.create(ContactsCreateRequest(
                givenName: "Morgan", familyName: "Lee",
                phones: [ContactsLabeledValue(label: "mobile", value: "(415) 555-0188")]
            ))
            Issue.record("Expected duplicate_contact")
        } catch let err as SmithError {
            #expect(err.code == "duplicate_contact")
            #expect(err.candidates?.map(\.id) == ["c-existing"])
        }

        #expect(repo.mutationCount == 0)
        let allowed = try service.create(ContactsCreateRequest(
            givenName: "Morgan", familyName: "Lee",
            phones: [ContactsLabeledValue(label: "mobile", value: "(415) 555-0188")],
            allowDuplicate: true
        ))
        #expect(allowed.results.first?.displayName == "Morgan Lee")
        #expect(repo.mutationCount == 1)

        let created = try service.create(ContactsCreateRequest(
            givenName: "Taylor", familyName: "Brooks",
            phones: [ContactsLabeledValue(label: "mobile", value: "(415) 555-0177")],
            emails: [ContactsLabeledValue(label: "work", value: "taylor@example.com")]
        ))
        #expect(created.resolvedExitCode == .success)
        #expect(created.results.first?.phones.first?.normalized == "+14155550177")
        #expect(repo.mutationCount == 2)
    }

    @Test("update modifies multi-value fields additively, supports --clear, and delete returns the old card")
    func additiveUpdateClearAndDelete() throws {
        let initial = ContactsFullCard(
            id: "c-upd", displayName: "Samira Chen", givenName: "Samira", familyName: "Chen",
            nickname: "Sam", jobTitle: "Lead",
            phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550150", normalized: "+14155550150")],
            emails: [ContactsLabeledValue(label: "home", value: "samira@home.example")],
            birthday: "1991-04-12"
        )
        let repo = FixtureContactsRepository(hasNotesEntitlement: false, cards: [initial])
        let service = ContactsService(repository: repo)

        let committed = try service.update(ContactsUpdateRequest(
            id: "c-upd", organizationName: "Cedar Works",
            clear: [.nickname, .birthday],
            addPhones: [ContactsLabeledValue(label: "work", value: "(415) 555-0151")],
            addEmails: [ContactsLabeledValue(label: "work", value: "samira@cedar.example")],
            removeEmails: ["samira@home.example"]
        ))
        #expect(committed.results.first?.after.phones.map(\.normalized) == ["+14155550150", "+14155550151"])
        #expect(committed.results.first?.after.emails.map(\.value) == ["samira@cedar.example"])
        #expect(committed.results.first?.before.phones.count == 1)
        #expect(committed.results.first?.after.organizationName == "Cedar Works")
        #expect(committed.results.first?.after.nickname == "")
        #expect(committed.results.first?.after.birthday == nil)
        #expect(repo.mutationCount == 1)

        let del = try service.delete(id: "c-upd")
        #expect(del.results.first?.deleted == true)
        #expect(del.results.first?.card.organizationName == "Cedar Works")
        #expect(repo.allCards.isEmpty)
    }

    @Test("CLI routes cobble contacts through Permission Host, exposes 6 slim verbs, and rejects --view and --note")
    func cliRoutingAndSubcommandSurface() async throws {
        let binary = try TestCLI.executable()
        let help = try await TestCLI.run(binary, ["contacts", "--help"])
        #expect(help.exitCode == 0)
        for verb in ["list", "get", "duplicates", "create", "update", "delete"] {
            #expect(help.stdout.contains(verb), "Missing verb \(verb) in cobble contacts --help")
        }
        #expect(!help.stdout.contains("find"))

        for verb in ["list", "get", "duplicates"] {
            let verbHelp = try await TestCLI.run(binary, ["contacts", verb, "--help"])
            #expect(verbHelp.exitCode == 0 && !verbHelp.stdout.contains("--view"))
        }
        for verb in ["create", "update"] {
            let verbHelp = try await TestCLI.run(binary, ["contacts", verb, "--help"])
            #expect(verbHelp.exitCode == 0 && !verbHelp.stdout.contains("--note"))
        }
        let rejectedCases: [[String]] = [
            ["contacts", "find", "Alex"],
            ["contacts", "list", "--view", "full"],
            ["contacts", "get", "card-1", "--view", "summary"],
            ["contacts", "duplicates", "--view", "full"],
            ["contacts", "create", "--given-name", "Ada", "--note", "No"],
            ["contacts", "update", "card-1", "--note", "No"]
        ]
        for args in rejectedCases {
            let res = try await TestCLI.run(binary, args)
            #expect(
                res.exitCode == SmithExitCode.usageError.rawValue,
                "Expected exit 2 for `cobble \(args.joined(separator: " "))`"
            )
        }

        let missingHomeURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-missing-con-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: missingHomeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: missingHomeURL) }
        let missingEnv = ["COBBLE_APP_BUNDLE": "/tmp/missing-contacts-\(UUID().uuidString)/Cobblesmith.app"]
        let missingHost = try await TestCLI.run(
            binary, ["contacts", "list", "--query", "Alex"], home: missingHomeURL.path, environment: missingEnv
        )
        #expect(missingHost.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        let errObj = (try JSONSerialization.jsonObject(with: Data(missingHost.stdout.utf8)) as? [String: Any])?["error"]
            as? [String: Any]
        #expect(errObj?["code"] as? String == "permission_host_missing")

        // Invalid update flags must fail with exit 2 before attempting Permission Host handoff.
        let badUpdate = try await TestCLI.run(
            binary, ["contacts", "update", "card-1", "--organization", "Northwind", "--clear", "organization"],
            home: missingHomeURL.path, environment: missingEnv
        )
        #expect(badUpdate.exitCode == SmithExitCode.usageError.rawValue)
    }
}

private enum ContactsFixtures {

    static func bulkPlusAlex() -> [ContactsFullCard] {
        var cards = (1...30).map { idx -> ContactsFullCard in
            let suffix = String(format: "%04d", idx)
            return ContactsFullCard(
                id: "card-\(suffix)",
                displayName: "Member \(suffix) Example",
                givenName: "Member \(suffix)",
                familyName: "Example",
                organizationName: "Example Org",
                phones: [
                    ContactsLabeledPhone(label: "mobile", value: "(415) 555-\(suffix)", normalized: "+1415555\(suffix)")
                ],
                emails: [ContactsLabeledValue(label: "work", value: "member\(suffix)@example.com")]
            )
        }
        cards.append(ContactsFullCard(
            id: "card-alex",
            displayName: "Alex Rivera",
            givenName: "Alex",
            familyName: "Rivera",
            nickname: "Al",
            organizationName: "Northwind Studio",
            phones: [ContactsLabeledPhone(label: "mobile", value: "(415) 555-0199", normalized: "+14155550199")],
            emails: [ContactsLabeledValue(label: "work", value: "alex.rivera@northwind.test")]
        ))
        return cards
    }

    static func fullCard() -> ContactsFullCard {
        ContactsFullCard(
            id: "card-full",
            displayName: "Jordan Patel",
            givenName: "Jordan",
            familyName: "Patel",
            nickname: "JP",
            organizationName: "Harbor Labs",
            jobTitle: "Principal Engineer",
            phones: [ContactsLabeledPhone(label: "mobile", value: "(212) 555-0142", normalized: "+12125550142")],
            emails: [ContactsLabeledValue(label: "work", value: "jordan@harbor.example")],
            addresses: [
                ContactsPostalAddress(
                    label: "work", street: "100 Main St", city: "Boston",
                    state: "MA", postalCode: "02110", country: "US"
                )
            ],
            urls: [ContactsLabeledValue(label: "homepage", value: "https://harbor.example")],
            birthday: "1990-05-14",
            socialProfiles: [ContactsSocialProfile(label: "work", service: "GitHub", username: "jpatel")],
            relations: [ContactsLabeledValue(label: "manager", value: "Casey Kim")],
            groups: ["Engineering"],
            note: "Private note that requires restricted entitlement"
        )
    }

    static func duplicateCards() -> [ContactsFullCard] {
        [
            ContactsFullCard(
                id: "c-1", displayName: "Casey Kim",
                phones: [ContactsLabeledPhone(label: "mobile", value: "(415) 555-0111", normalized: "+14155550111")],
                emails: [ContactsLabeledValue(label: "work", value: "Casey@Example.com")]
            ),
            ContactsFullCard(
                id: "c-2", displayName: "Casey K.",
                phones: [ContactsLabeledPhone(label: "home", value: "+1 415 555 0111", normalized: "+14155550111")]
            ),
            ContactsFullCard(
                id: "c-3", displayName: "Casey Work",
                emails: [ContactsLabeledValue(label: "work", value: "casey@example.com")]
            ),
            ContactsFullCard(
                id: "c-4", displayName: "Unique Person",
                emails: [ContactsLabeledValue(label: "home", value: "unique@example.com")]
            )
        ]
    }
}
