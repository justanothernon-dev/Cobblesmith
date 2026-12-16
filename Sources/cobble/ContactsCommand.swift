import ArgumentParser
import CobbleContacts
import SmithCore
import SmithIdentity

extension ContactsClearableField: ExpressibleByArgument {}

struct ContactsCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "contacts",
        abstract: "List, inspect, and safely manage Apple Contacts cards as JSON.",
        subcommands: [List.self, Get.self, Duplicates.self, Create.self, Update.self, Delete.self]
    )

    @OptionGroup var options: CobbleOptions

    fileprivate struct List: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List or filter Contact Cards.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(execute) }
        @Option(help: "Filter by name, organization, email address, or phone digits.") var query: String?
        @Option(help: "Maximum cards per page (default: 25).") var limit: Int?
        @Option(help: "Continue from nextCursor for the same query.") var cursor: String?
        @Flag(help: "Return all matching cards.") var all = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsCompactCard> {
            try service.list(query: query, options: ContactsListOptions(limit: limit, cursor: cursor, all: all))
        }
    }

    fileprivate struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read a full Contact Card by ID.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(execute) }
        @Argument(help: "Contact Card ID.") var id: String

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
            try service.get(id: id)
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
        var route: CommandRoute { .contacts(write: true, execute) }
        @OptionGroup var fields: ContactsScalarOptions
        @Option(help: "Repeatable [label:]phone.") var phone: [String] = []
        @Option(help: "Repeatable [label:]email.") var email: [String] = []
        @Option(help: "Repeatable [label:]URL.") var url: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country.") var address: [String] = []
        @Flag(help: "Allow a phone or email already used by another card.") var allowDuplicate = false

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
            try service.create(ContactsCreateRequest(
                givenName: fields.givenName, familyName: fields.familyName, nickname: fields.nickname,
                organizationName: fields.organization, jobTitle: fields.jobTitle, birthday: fields.birthday,
                phones: phone.map { try .parse($0) }, emails: email.map { try .parse($0) },
                urls: url.map { try .parse($0, allowingURL: true) },
                addresses: address.map(ContactsPostalAddress.parse),
                allowDuplicate: allowDuplicate
            ))
        }
    }

    fileprivate struct Update: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Update selected fields on a Contact Card.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(write: true, execute) }
        @OptionGroup var fields: ContactsScalarOptions
        @Argument(help: "Contact Card ID.") var id: String
        @Option(help: "Clear field (given-name|family-name|nickname|organization|job-title|birthday).")
        var clear: [ContactsClearableField] = []
        @Option(help: "Repeatable [label:]phone to add.") var addPhone: [String] = []
        @Option(help: "Repeatable [label:]phone to remove.") var removePhone: [String] = []
        @Option(help: "Repeatable [label:]email to add.") var addEmail: [String] = []
        @Option(help: "Repeatable [label:]email to remove.") var removeEmail: [String] = []
        @Option(help: "Repeatable [label:]URL to add.") var addURL: [String] = []
        @Option(help: "Repeatable [label:]URL to remove.") var removeURL: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country to add.") var addAddress: [String] = []
        @Option(help: "Repeatable [label:]street|city|state|postalCode|country to match and remove.")
        var removeAddress: [String] = []

        func validate() throws {
            do {
                try makeRequest().validate()
            } catch let error as SmithError {
                throw ValidationError(error.message)
            }
        }

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsUpdateReceipt> {
            try service.update(try makeRequest())
        }

        private func makeRequest() throws -> ContactsUpdateRequest {
            ContactsUpdateRequest(
                id: id, givenName: fields.givenName, familyName: fields.familyName, nickname: fields.nickname,
                organizationName: fields.organization, jobTitle: fields.jobTitle, birthday: fields.birthday,
                clear: clear,
                addPhones: try addPhone.map { try .parse($0) }, removePhones: removePhone,
                addEmails: try addEmail.map { try .parse($0) }, removeEmails: removeEmail,
                addURLs: try addURL.map { try .parse($0, allowingURL: true) }, removeURLs: removeURL,
                addAddresses: try addAddress.map(ContactsPostalAddress.parse), removeAddresses: removeAddress
            )
        }
    }

    fileprivate struct Delete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a Contact Card by ID.")

        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .contacts(write: true, execute) }
        @Argument(help: "Contact Card ID.") var id: String

        func execute(_ service: ContactsService) throws -> SmithPage<ContactsOutcomeExtras, ContactsDeleteReceipt> {
            try service.delete(id: id)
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
}

private extension CommandRoute {
    /// A Contacts command over the host's shared contact cache, or a direct-run cache in the live Contacts region;
    /// `write` sends it through the Contacts Write Lane.
    static func contacts<Item: Encodable & Sendable>(
        write: Bool = false,
        _ execute: @escaping (ContactsService) throws -> SmithPage<ContactsOutcomeExtras, Item>
    ) -> CommandRoute {
        let body: Body = { _, _, host in
            let resolver = host?.contactResolver ?? ContactResolver(defaultRegion: ContactResolver.defaultRegionCode())
            let result = try execute(ContactsService(contactResolver: resolver))
            return try SmithRenderer.renderList(result)
        }
        guard write else { return .host(domain: CobbleContactsDomain.descriptor, body) }
        return .write(to: CobbleContactsDomain.descriptor, body)
    }
}
