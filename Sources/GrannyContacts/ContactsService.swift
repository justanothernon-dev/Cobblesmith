import Foundation
import GrannyCore

/// Service facade implementing `granny contacts` reads, duplicate scanning, and safe writes.
public struct ContactsService: Sendable {
    private let repository: any ContactsRepository
    private let contactResolver: ContactResolver

    public init(
        repository: any ContactsRepository = LiveContactsRepository(),
        defaultRegion: String = "US"
    ) {
        self.repository = repository
        self.contactResolver = ContactResolver(
            store: FixtureContactStore(status: .denied),
            defaultRegion: defaultRegion
        )
    }

    public func find(
        query: String,
        options: ContactsFindOptions = ContactsFindOptions()
    ) throws -> ContactsReadOutput<ContactsCompactCard> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.find not yet implemented.")
    }

    public func get(id: String) throws -> ContactsReadOutput<ContactsFullCard> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.get not yet implemented.")
    }

    public func duplicates() throws -> ContactsReadOutput<ContactsDuplicateGroup> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.duplicates not yet implemented.")
    }

    public func create(_ request: ContactsCreateRequest) throws -> ContactsReadOutput<ContactsFullCard> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.create not yet implemented.")
    }

    public func update(_ request: ContactsUpdateRequest) throws -> ContactsReadOutput<ContactsUpdateReceipt> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.update not yet implemented.")
    }

    public func delete(id: String, dryRun: Bool = false) throws -> ContactsReadOutput<ContactsDeleteReceipt> {
        throw GrannyError(code: "not_implemented", message: "ContactsService.delete not yet implemented.")
    }
}
