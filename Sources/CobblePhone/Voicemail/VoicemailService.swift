import Foundation
import SmithCore
import SmithIdentity

/// Query filter options for `VoicemailService.list(_:)` and `VoicemailService.search(...)`.
public struct VoicemailListFilter: Sendable, Equatable {
    public let from: String?
    public let since: Date?
    public let before: Date?
    public let kind: VoicemailKind?
    public let mailbox: VoicemailMailboxFilter
    public let unreadOnly: Bool
    public let limit: Int
    public let cursor: PhoneCursor?
    public let view: OutputView

    public init(
        from: String? = nil,
        since: Date? = nil,
        before: Date? = nil,
        kind: VoicemailKind? = nil,
        mailbox: VoicemailMailboxFilter = .inbox,
        unreadOnly: Bool = false,
        limit: Int = VoicemailSchemaConstants.defaultLimit,
        cursor: PhoneCursor? = nil,
        view: OutputView = .summary
    ) {
        self.from = from
        self.since = since
        self.before = before
        self.kind = kind
        self.mailbox = mailbox
        self.unreadOnly = unreadOnly
        self.limit = limit
        self.cursor = cursor
        self.view = view
    }
}

/// Passive read-only macOS Voicemail service over `FaceTimeMessageStore-local.sqlitedb`.
public struct VoicemailService: Sendable {
    public let dataStoreURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode
    public let contactResolver: ContactResolver
    public let now: @Sendable () -> Date
    public let searchRowScanBudget: Int
    public let searchTranscriptDecodeBudget: Int

    public init(
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init,
        searchRowScanBudget: Int = VoicemailSchemaConstants.searchRowScanBudget,
        searchTranscriptDecodeBudget: Int = VoicemailSchemaConstants.searchTranscriptDecodeBudget
    ) {
        self.dataStoreURL = dataStoreURL
        self.environment = environment
        self.executionMode = executionMode
        self.contactResolver = contactResolver
        self.now = now
        self.searchRowScanBudget = searchRowScanBudget
        self.searchTranscriptDecodeBudget = searchTranscriptDecodeBudget
    }

    public func list(
        _ filter: VoicemailListFilter = VoicemailListFilter()
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        throw SmithError(code: "unimplemented", message: "VoicemailService.list stub")
    }

    public func search(
        query: String,
        filter: VoicemailListFilter = VoicemailListFilter(),
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        throw SmithError(code: "unimplemented", message: "VoicemailService.search stub")
    }

    public func get(
        id: String,
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        throw SmithError(code: "unimplemented", message: "VoicemailService.get stub")
    }

    public func transcript(
        id: String,
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailTranscriptItem> {
        throw SmithError(code: "unimplemented", message: "VoicemailService.transcript stub")
    }
}
