import Foundation
import SmithCore
import SmithIdentity

/// Service facade for Contact Card reads, duplicate scans, and verified writes.
public struct ContactsService: Sendable {
    let repository: any ContactsRepository
    private let contactResolver: ContactResolver

    public init(
        repository: (any ContactsRepository)? = nil,
        contactResolver: ContactResolver? = nil,
        defaultRegion: String = "US"
    ) {
        let resolver = contactResolver ?? (repository as? LiveContactsRepository)?.contactResolver
            ?? ContactResolver(defaultRegion: defaultRegion)
        self.repository = repository ?? LiveContactsRepository(contactResolver: resolver)
        self.contactResolver = resolver
    }

    public func find(
        query: String,
        options: ContactsFindOptions = ContactsFindOptions()
    ) throws -> ContactsReadOutput<ContactsCompactCard> {
        try requirePermission()
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let page = try ContactsPage(options: options, query: search)
        let digits = search.allSatisfy { $0.isWhitespace || "+().-".contains($0) || $0.isNumber }
            ? Self.phoneDigits(search) : ""
        let matches = try repository.fetchHandleCards().filter { card in
            let names = [card.displayName, card.givenName, card.familyName, card.nickname, card.organizationName]
            return search.isEmpty || names.contains { $0.lowercased().contains(search) }
                || card.emails.contains { Self.normalizeEmail($0.value).contains(search) }
                || (!digits.isEmpty && card.phones.contains {
                    Self.phoneDigits(normalizedPhoneValue($0)).contains(digits)
                })
        }.sorted { ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id) }

        let start = min(page.offset, matches.count)
        let end = start + min(page.limit, matches.count - start)
        let next = end < matches.count ? try page.cursor(at: end) : nil
        let meta = ContactsMeta(
            command: "contacts find", contactsAccess: ContactsAccessStatus.granted.rawValue,
            query: query, total: matches.count, truncated: next != nil, nextCursor: next
        )
        return ContactsReadOutput(meta: meta, results: matches[start..<end].map { card in
            var normalized = card
            normalized.phones = normalizedPhones(card.phones)
            return normalized
        })
    }

    public func get(id: String) throws -> ContactsReadOutput<ContactsFullCard> {
        try requirePermission()
        return output("get", try existingCard(id: id))
    }

    public func duplicates() throws -> ContactsReadOutput<ContactsDuplicateGroup> {
        try requirePermission()
        let cards = try repository.fetchHandleCards()
        var groups: [Handle: [String: ContactsDuplicateMember]] = [:]
        for card in cards {
            let member = ContactsDuplicateMember(id: card.id, displayName: card.displayName)
            for handle in handles(phones: card.phones, emails: card.emails) {
                groups[handle, default: [:]][card.id] = member
            }
        }
        let duplicates = groups.keys.sorted { ($0.kind.rawValue, $0.value) < ($1.kind.rawValue, $1.value) }
            .compactMap { handle -> ContactsDuplicateGroup? in
                guard let members = groups[handle], members.count > 1 else { return nil }
                let sorted = members.values.sorted {
                    ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id)
                }
                return ContactsDuplicateGroup(handle: handle.value, kind: handle.kind.rawValue, contacts: sorted)
            }
        let meta = ContactsMeta(
            command: "contacts duplicates", contactsAccess: ContactsAccessStatus.granted.rawValue,
            cardsScanned: cards.count
        )
        return ContactsReadOutput(meta: meta, results: duplicates)
    }

    func requirePermission() throws {
        let status = repository.authorizationStatus()
        guard status == .granted else { throw ContactsErrors.permissionRequired(status) }
    }

    func existingCard(id: String) throws -> ContactsFullCard {
        let includeNotes = repository.hasNotesEntitlement()
        guard var card = try repository.fetchContact(id: id, includeNotes: includeNotes) else {
            throw ContactsErrors.notFound(id)
        }
        card.phones = normalizedPhones(card.phones)
        if !includeNotes {
            card.note = nil
        }
        return card
    }

    func output<Item>(_ command: String, _ result: Item, dryRun: Bool = false) -> ContactsReadOutput<Item> {
        let meta = ContactsMeta(
            command: "contacts \(command)", contactsAccess: ContactsAccessStatus.granted.rawValue, dryRun: dryRun
        )
        return ContactsReadOutput(meta: meta, results: [result])
    }

    func invalidateAfterWrite() {
        // The live repository invalidates its own resolver immediately after saving.
        if (repository as? LiveContactsRepository)?.contactResolver !== contactResolver {
            contactResolver.invalidate()
        }
    }

    func normalize(_ handle: String) -> String {
        contactResolver.normalizeHandle(handle)
    }

    static func normalizeEmail(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func normalizedPhones(_ phones: [ContactsLabeledPhone]) -> [ContactsLabeledPhone] {
        phones.map { ContactsLabeledPhone(label: $0.label, value: $0.value, normalized: normalizedPhoneValue($0)) }
    }

    private func normalizedPhoneValue(_ phone: ContactsLabeledPhone) -> String {
        phone.normalized.isEmpty ? normalize(phone.value) : phone.normalized
    }

    func checkDuplicates(for card: ContactsFullCard) throws {
        let requested = handles(phones: card.phones, emails: card.emails)
        guard !requested.isEmpty else { return }
        let candidates = try repository.fetchHandleCards().compactMap { existing -> SmithCandidate? in
            let shared = requested.intersection(handles(phones: existing.phones, emails: existing.emails))
            guard !shared.isEmpty else { return nil }
            return SmithCandidate(
                id: existing.id, displayName: existing.displayName, handles: Set(shared.map(\.value)).sorted()
            )
        }.sorted { ($0.displayName.lowercased(), $0.id) < ($1.displayName.lowercased(), $1.id) }
        guard candidates.isEmpty else {
            throw SmithError(
                code: "duplicate_contact",
                message: "Existing Contact Cards already have a supplied phone or email Handle.",
                exitCode: .permissionOrGuardBlocked,
                hint: "Review the candidates before using --allow-duplicate.",
                candidates: candidates
            )
        }
    }

    private enum HandleKind: String { case phone, email }

    private struct Handle: Hashable {
        let kind: HandleKind
        let value: String
    }

    private func handles(phones: [ContactsLabeledPhone], emails: [ContactsLabeledValue]) -> Set<Handle> {
        let values = phones.map { Handle(kind: .phone, value: normalizedPhoneValue($0)) }
            + emails.map { Handle(kind: .email, value: Self.normalizeEmail($0.value)) }
        return Set(values.filter { !$0.value.isEmpty })
    }

    private static func phoneDigits(_ value: String) -> String {
        value.compactMap(\.wholeNumberValue).map(String.init).joined()
    }
}

private struct ContactsPage {
    private struct Cursor: Codable {
        let query: String
        let offset: Int
    }

    let limit: Int
    let offset: Int
    let query: String

    init(options: ContactsFindOptions, query: String) throws {
        self.query = query
        if let requestedLimit = options.limit, requestedLimit <= 0 {
            throw ContactsErrors.usage("--limit must be greater than zero.")
        }
        limit = options.all ? .max : options.limit ?? 25
        if let token = options.cursor {
            guard let data = Data(base64Encoded: token),
                  let cursor = try? JSONDecoder().decode(Cursor.self, from: data),
                  cursor.query == query, cursor.offset > 0 else {
                throw ContactsErrors.usage("Use the nextCursor from a previous Contacts find with the same query.")
            }
            offset = options.all ? 0 : cursor.offset
        } else {
            offset = 0
        }
    }

    func cursor(at offset: Int) throws -> String {
        try JSONEncoder().encode(Cursor(query: query, offset: offset)).base64EncodedString()
    }
}
