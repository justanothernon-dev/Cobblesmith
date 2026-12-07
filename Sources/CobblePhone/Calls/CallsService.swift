import Foundation
import SmithCore
import SmithIdentity

/// Query filter options for `CallsService.list(_:)`.
public struct CallsListFilter: Sendable, Equatable {
    public let direction: CallDirection?
    public let service: CallServiceKind?
    public let media: CallMediaKind?
    public let contact: String?
    public let since: Date?
    public let before: Date?
    public let unreadOnly: Bool
    public let limit: Int
    public let cursor: PhoneCursor?
    public let view: OutputView

    public init(
        direction: CallDirection? = nil,
        service: CallServiceKind? = nil,
        media: CallMediaKind? = nil,
        contact: String? = nil,
        since: Date? = nil,
        before: Date? = nil,
        unreadOnly: Bool = false,
        limit: Int = CallsSchemaConstants.defaultLimit,
        cursor: PhoneCursor? = nil,
        view: OutputView = .summary
    ) {
        self.direction = direction
        self.service = service
        self.media = media
        self.contact = contact
        self.since = since
        self.before = before
        self.unreadOnly = unreadOnly
        self.limit = limit
        self.cursor = cursor
        self.view = view
    }
}

/// Passive read-only macOS Call History service over `CallHistory.storedata`.
public struct CallsService: Sendable {
    public let storeURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode
    public let contactResolver: ContactResolver
    public let now: @Sendable () -> Date

    public init(
        storeURL: URL = CallsStorePaths.defaultDatabaseURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.storeURL = storeURL
        self.environment = environment
        self.executionMode = executionMode
        self.contactResolver = contactResolver
        self.now = now
    }

    public func list(
        _ filter: CallsListFilter = CallsListFilter()
    ) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem> {
        throw SmithError(code: "unimplemented", message: "CallsService.list stub")
    }

    public func get(
        id: String, view: OutputView = .full
    ) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem> {
        throw SmithError(code: "unimplemented", message: "CallsService.get stub")
    }
}
