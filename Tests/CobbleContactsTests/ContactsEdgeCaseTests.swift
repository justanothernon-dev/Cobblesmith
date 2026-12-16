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

    @Test("list matches email substrings including domains and local parts case-insensitively")
    func listMatchesEmailSubstrings() throws {
        let card = ContactsFullCard(
            id: "c-email",
            displayName: "Pat Taylor",
            emails: [ContactsLabeledValue(label: "work", value: "p.taylor@HarborLabs.example")]
        )
        let service = ContactsService(repository: FixtureContactsRepository(cards: [card]))

        #expect(try service.list(query: "@harborlabs.example").results.map(\.id) == ["c-email"])
        #expect(try service.list(query: "p.taylor").results.map(\.id) == ["c-email"])
        #expect(try service.list(query: "harborlabs").results.map(\.id) == ["c-email"])
    }

    @Test("update with a failed post-save readback is contact_write_unverified with retrySafe false in CLI JSON")
    func failedUpdateReadbackIsUnverifiedWrite() throws {
        let initial = ContactsFullCard(
            id: "c-gone", displayName: "Dana Park", givenName: "Dana", familyName: "Park", organizationName: "Old Corp"
        )
        let repository = RecordingRepository(card: initial, missingAfterWrite: true)
        let service = ContactsService(repository: repository)
        do {
            _ = try service.update(ContactsUpdateRequest(id: "c-gone", organizationName: "New Corp"))
            Issue.record("Expected contact_write_unverified on failed update readback")
        } catch let error as SmithError {
            #expect(error.code == "contact_write_unverified")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)

            let rendered = PermissionHostOneShotResult(error: error)
            let json = try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any]
            let payload = json?["error"] as? [String: Any]
            #expect(payload?["retrySafe"] as? Bool == false)
        }
        #expect(repository.operations == ["update:c-gone"])
    }

    @Test("delete saves once and returns the pre-delete card without a post-delete existence read")
    func deleteSavesOnceAndReturnsSnapshot() throws {
        let card = ContactsFullCard(id: "fixture", displayName: "Fixture", organizationName: "Fixture")
        let repository = RecordingRepository(card: card, missingAfterWrite: true)
        let receipt = try #require(try ContactsService(repository: repository).delete(id: card.id).results.first)
        #expect(receipt.deleted && receipt.card == card)
        #expect(repository.operations == ["delete:\(card.id)"])
    }

    @Test("MCSM-13: built-in labels read and write through one canonical English table")
    func builtInLabelsRoundTripCanonically() {
        #expect(LiveContactStore.displayLabel(CNLabelPhoneNumberiPhone) == "iPhone")
        #expect(LiveContactStore.displayLabel(CNLabelPhoneNumberAppleWatch) == "Apple Watch")
        #expect(LiveContactStore.displayLabel(CNLabelEmailiCloud) == "iCloud")
        #expect(LiveContactStore.displayLabel(CNLabelWork) == "work")
        #expect(LiveContactStore.nativeLabel("IPHONE") == CNLabelPhoneNumberiPhone)
        #expect(LiveContactStore.nativeLabel("apple watch") == CNLabelPhoneNumberAppleWatch)
        #expect(LiveContactStore.nativeLabel("Gym locker") == "Gym locker")
        #expect(LiveContactStore.displayLabel(nil) == nil && LiveContactStore.nativeLabel(nil) == nil)
        for entry in LiveContactStore.builtInLabels {
            #expect(LiveContactStore.displayLabel(LiveContactStore.nativeLabel(entry.canonical)) == entry.canonical)
        }
    }

    @Test("MCSM-13: the live default region is an uppercased Contacts country code while the init stays US")
    func defaultRegionCodeIsUppercased() {
        let code = ContactResolver.defaultRegionCode()
        #expect(!code.isEmpty && code == code.uppercased())
        #expect(ContactResolver().normalizeHandle("(415) 555-0123") == "+14155550123")
    }

    @Test("MCSM-13: CNError validation names allow-listed key paths from top-level and nested errors only")
    func validationErrorAggregatesAllowListedKeyPaths() {
        let child = NSError(domain: CNErrorDomain, code: CNError.Code.validationTypeMismatch.rawValue, userInfo: [
            CNErrorUserInfoKeyPathsKey: [CNContactPhoneNumbersKey, CNContactGivenNameKey],
            NSLocalizedDescriptionKey: "Invalid value 555-SECRET"
        ])
        let error = CNError(.validationMultipleErrors, userInfo: [
            CNErrorUserInfoKeyPathsKey: [CNContactNoteKey, "privateInternalKey", CNContactGivenNameKey],
            CNErrorUserInfoValidationErrorsKey: [child]
        ])
        let failure = LiveContactsRepository.validationFailure(error)
        #expect(failure.code == "usage_error")
        #expect(failure.message
            == "Apple Contacts rejected one or more Contact Card values: givenName, note, phoneNumbers.")
        #expect(!failure.message.contains("privateInternalKey") && !failure.message.contains("SECRET"))
        let bare = LiveContactsRepository.validationFailure(CNError(.validationConfigurationError))
        #expect(bare.message == "Apple Contacts rejected one or more Contact Card values.")
    }

    @Test("phones[] encodes one value key (E.164 when valid, raw otherwise) and omits blank labels")
    func phonesEncodeSingleValueKeyWithoutNormalized() throws {
        let card = ContactsFullCard(
            id: "card-phones",
            displayName: "Phone Fixture",
            phones: [
                ContactsLabeledPhone(label: "mobile", value: "(415) 555-0199", normalized: ""),
                ContactsLabeledPhone(label: "", value: "ext 402", normalized: "")
            ]
        )
        let service = ContactsService(repository: FixtureContactsRepository(cards: [card]))
        let fetched = try #require(try service.get(id: "card-phones").results.first)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fetched)) as? [String: Any])
        let phones = try #require(json["phones"] as? [[String: Any]])
        #expect(phones.count == 2)
        #expect(phones[0]["label"] as? String == "mobile")
        #expect(phones[0]["value"] as? String == "+14155550199")
        #expect(phones[0]["normalized"] == nil)
        #expect(phones[1]["label"] == nil)
        #expect(phones[1]["value"] as? String == "ext 402")
        #expect(phones[1]["normalized"] == nil)

        // Empty or whitespace-only phone entries never emit "value":"" and are omitted from card phones[].
        let emptyPhone = ContactsLabeledPhone(label: "mobile", value: "", normalized: "")
        let whitespacePhone = ContactsLabeledPhone(label: "  ", value: "   ", normalized: "")
        for blank in [emptyPhone, whitespacePhone] {
            let blankJSON = try #require(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(blank)) as? [String: Any]
            )
            #expect(blankJSON["value"] == nil && blankJSON["normalized"] == nil)
        }

        let cardWithOnlyEmptyPhone = ContactsFullCard(
            id: "card-empty-phone", displayName: "Empty Phone", givenName: "Empty",
            phones: [emptyPhone, whitespacePhone]
        )
        let emptyCardJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(cardWithOnlyEmptyPhone)) as? [String: Any]
        )
        #expect(emptyCardJSON["phones"] == nil)
    }

    @Test("list validates --limit and --cursor even when --all is set")
    func listAllStillValidatesLimitAndCursor() {
        let service = ContactsService(repository: FixtureContactsRepository(cards: []))
        #expect(throws: SmithError.self) {
            _ = try service.list(query: "a", options: ContactsListOptions(limit: 0, all: true))
        }
        #expect(throws: SmithError.self) {
            _ = try service.list(query: "a", options: ContactsListOptions(cursor: "not-base64", all: true))
        }
    }
}

/// Serves one card and records writes; with `missingAfterWrite` the card reads back as gone after any write.
private final class RecordingRepository: ContactsRepository, @unchecked Sendable {
    private let card: ContactsFullCard
    private let missingAfterWrite: Bool
    private(set) var operations: [String] = []

    init(card: ContactsFullCard, missingAfterWrite: Bool) {
        self.card = card
        self.missingAfterWrite = missingAfterWrite
    }

    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func fetchHandleCards() throws -> [ContactsCompactCard] { [] }
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        id == card.id && !(missingAfterWrite && !operations.isEmpty) ? card : nil
    }
    func createContact(_ card: ContactsFullCard) throws -> String { card.id }
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws {
        operations.append("update:\(card.id)")
    }
    func deleteContact(id: String) throws {
        operations.append("delete:\(id)")
    }
}
