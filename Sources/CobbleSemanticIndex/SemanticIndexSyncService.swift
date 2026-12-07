import Foundation
import SmithCore
import SmithMLContract

/// Incremental and full-rebuild ingestion into `SemanticIndexDatabase`, calling an embedder only for vectors.
public struct SemanticIndexSyncService: Sendable {
    public typealias SourceFetcher = @Sendable (SearchDomainKind, String?) async throws -> [SemanticSourceDocument]
    public typealias BatchEmbedder = @Sendable ([String]) async throws -> EmbeddedTextBatch

    public let databaseURL: URL
    public let fetchDocuments: SourceFetcher
    public let embedTexts: BatchEmbedder

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        fetchDocuments: @escaping SourceFetcher,
        embedTexts: @escaping BatchEmbedder
    ) {
        self.databaseURL = databaseURL
        self.fetchDocuments = fetchDocuments
        self.embedTexts = embedTexts
    }

    public func sync(
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        scopeToken: String? = nil,
        scopeDocument: ScopeFileDocument? = nil,
        registry: DomainRegistry = .shared,
        rebuildFirst: Bool = false,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) async throws -> SearchIndexStatus {
        _ = (
            requestedDomains, requestedAccount, scopeToken, scopeDocument,
            registry, rebuildFirst, now, staleAfterHours
        )
        throw SmithError(code: "not_implemented", message: "SemanticIndexSyncService.sync pending Slice 5")
    }
}
