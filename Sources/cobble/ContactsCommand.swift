import ArgumentParser
import CobbleContacts
import SmithCore

struct ContactsCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "contacts",
        abstract: "Search, inspect, and safely manage Apple Contacts cards as JSON.",
        subcommands: [Find.self, Get.self, Duplicates.self, Create.self, Update.self, Delete.self]
    )

    @OptionGroup var options: CobbleOptions

    fileprivate struct Find: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Search Contact Cards.", aliases: ["search"])

        static let defaultView: OutputView = .summary

        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .contacts(execute) }
        @Argument(help: "Name, organization, email address, or phone digits.") var query: String
        @Option(help: "Maximum cards per page (default: 25).") var limit: Int?
        @Option(help: "Continue from nextCursor for the same query.") var cursor: String?
        @Flag(help: "Return all matching cards.") var all = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsCompactCard> {
            let view = viewOptions.view ?? Self.defaultView
            return try service.find(query: query, options: ContactsFindOptions(
                limit: limit, cursor: cursor, all: all, view: view
            ))
        }
    }

    fileprivate struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read a full Contact Card by ID.")

        static let defaultView: OutputView = .full

        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .contacts(execute) }
        @Argument(help: "Contact Card ID.") var id: String

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
            try service.get(id: id, view: viewOptions.view ?? Self.defaultView)
        }
    }

    fileprivate struct Duplicates: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Find phone and email Handles shared by cards.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(execute) }

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsDuplicateGroup> {
            try service.duplicates()
        }
    }

    fileprivate struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Create a Contact Card after checking for duplicates."
        )

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(dryRun: dryRun, execute) }
        @OptionGroup var fields: ContactsScalarOptions
        @Option(help: "Repeatable [label:]phone.") var phone: [String] = []
        @Option(help: "Repeatable [label:]email.") var email: [String] = []
        @Option(help: "Repeatable [label:]URL.") var url: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country.") var address: [String] = []
        @Flag(help: "Allow a phone or email already used by another card.") var allowDuplicate = false
        @Flag(help: "Validate and preview the card without saving.") var dryRun = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
            try service.create(ContactsCreateRequest(
                givenName: fields.givenName, familyName: fields.familyName, nickname: fields.nickname,
                organizationName: fields.organization, jobTitle: fields.jobTitle, birthday: fields.birthday,
                phones: phone.map { try .parse($0) }, emails: email.map { try .parse($0) },
                urls: url.map { try .parse($0, allowingURL: true) },
                addresses: address.map(ContactsPostalAddress.parse),
                note: fields.note, allowDuplicate: allowDuplicate, dryRun: dryRun
            ))
        }
    }

    fileprivate struct Update: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Update selected fields on a Contact Card.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(dryRun: dryRun, execute) }
        @OptionGroup var fields: ContactsScalarOptions
        @Argument(help: "Contact Card ID.") var id: String
        @Option(help: "Repeatable [label:]phone to add.") var addPhone: [String] = []
        @Option(help: "Repeatable [label:]phone to remove.") var removePhone: [String] = []
        @Option(help: "Repeatable [label:]email to add.") var addEmail: [String] = []
        @Option(help: "Repeatable [label:]email to remove.") var removeEmail: [String] = []
        @Option(help: "Repeatable [label:]URL to add.") var addURL: [String] = []
        @Option(help: "Repeatable [label:]URL to remove.") var removeURL: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country to add.") var addAddress: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country to match and remove.")
        var removeAddress: [String] = []
        @Flag(help: "Show the before and after cards without saving.") var dryRun = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsUpdateReceipt> {
            try service.update(ContactsUpdateRequest(
                id: id, givenName: fields.givenName, familyName: fields.familyName, nickname: fields.nickname,
                organizationName: fields.organization, jobTitle: fields.jobTitle, birthday: fields.birthday,
                addPhones: addPhone.map { try .parse($0) }, removePhones: removePhone,
                addEmails: addEmail.map { try .parse($0) }, removeEmails: removeEmail,
                addURLs: addURL.map { try .parse($0, allowingURL: true) }, removeURLs: removeURL,
                addAddresses: addAddress.map(ContactsPostalAddress.parse), removeAddresses: removeAddress,
                note: fields.note, dryRun: dryRun
            ))
        }
    }

    fileprivate struct Delete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a Contact Card by ID and verify removal.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(dryRun: dryRun, execute) }
        @Argument(help: "Contact Card ID.") var id: String
        @Flag(help: "Show the card to delete without saving.") var dryRun = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsDeleteReceipt> {
            try service.delete(id: id, dryRun: dryRun)
        }
    }
}

private struct ContactsScalarOptions: ParsableArguments {
    @Option(help: "Given name.") var givenName: String?
    @Option(help: "Family name.") var familyName: String?
    @Option(help: "Nickname.") var nickname: String?
    @Option(help: "Organization name.") var organization: String?
    @Option(help: "Job title.") var jobTitle: String?
    @Option(parsing: .unconditional, help: "Birthday in YYYY-MM-DD or --MM-DD format.") var birthday: String?
    @Option(help: "Contact note. Requires Apple's restricted notes entitlement.") var note: String?
}

private extension CommandRoute {
    /// A Contacts command over the host's shared contact cache; passing `dryRun` makes it a write.
    static func contacts<Item: Encodable & Sendable>(
        dryRun: Bool? = nil,
        _ execute: @escaping (ContactsService) throws -> SmithPage<ContactsOutcomeExtras, Item>
    ) -> CommandRoute {
        let body: Body = { _, _, host in
            let result = try execute(ContactsService(contactResolver: host?.contactResolver))
            return try SmithRenderer.renderList(result)
        }
        guard let dryRun else { return .host(domain: CobbleContactsDomain.descriptor, body) }
        return .write(to: CobbleContactsDomain.descriptor, dryRun: dryRun, body)
    }
}
