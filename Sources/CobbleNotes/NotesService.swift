import Foundation
import SmithCore
import SmithVision

/// Configuration dependencies injected into `NotesService`.
public struct NotesServiceConfiguration: Sendable {
    public var storeRootURL: URL?
    public var config: SmithConfig
    public var scopeRule: ScopeDomainRule?
    public var environment: any SystemEnvironment
    public var visionExtractor: any DocumentVisionExtractor
    public var isNotesAppRunning: (@Sendable () -> Bool)?
    public var exportValidationContext: SmithPathValidationContext?

    public init(
        storeRootURL: URL? = nil,
        config: SmithConfig = .default,
        scopeRule: ScopeDomainRule? = nil,
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
        isNotesAppRunning: (@Sendable () -> Bool)? = nil,
        exportValidationContext: SmithPathValidationContext? = nil
    ) {
        self.storeRootURL = storeRootURL
        self.config = config
        self.scopeRule = scopeRule
        self.environment = environment
        self.visionExtractor = visionExtractor
        self.isNotesAppRunning = isNotesAppRunning
        self.exportValidationContext = exportValidationContext
    }
}

/// Passive single-snapshot read facade for Apple Notes (`CobbleNotes`).
public struct NotesService: Sendable {
    public let configuration: NotesServiceConfiguration

    public init(_ configuration: NotesServiceConfiguration = .init()) {
        self.configuration = configuration
    }

    public func accounts() throws -> SmithPage<EmptyOutcomeExtras, NotesAccountItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.accounts stub.")
    }

    public func folders(
        account: String? = nil,
        includeTrashed: Bool = false
    ) throws -> SmithPage<EmptyOutcomeExtras, NotesFolderItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.folders stub.")
    }

    public func list(
        _ query: NotesListQuery = .init()
    ) throws -> SmithPage<EmptyOutcomeExtras, NoteReadItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.list stub.")
    }

    public func get(
        id: String,
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<EmptyOutcomeExtras, NoteReadItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.get stub.")
    }

    public func search(
        _ query: NotesSearchQuery = .init()
    ) throws -> SmithPage<NotesSearchOutcomeExtras, NoteReadItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.search stub.")
    }

    public func tags(account: String? = nil) throws -> SmithPage<EmptyOutcomeExtras, NotesTagItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.tags stub.")
    }

    public func inspectAttachments(
        noteId: String,
        attachmentId: String? = nil,
        extractDocument: Bool = false
    ) async throws -> SmithPage<EmptyOutcomeExtras, NotesAttachmentInspectItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.inspectAttachments stub.")
    }

    public func exportAttachments(
        _ request: NotesAttachmentExportRequest
    ) throws -> SmithPage<EmptyOutcomeExtras, NotesAttachmentExportItem> {
        throw SmithError(code: "not_implemented", message: "NotesService.exportAttachments stub.")
    }
}
