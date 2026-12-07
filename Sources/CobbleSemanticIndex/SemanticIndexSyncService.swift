import Darwin
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Incremental and full-rebuild ingestion into `SemanticIndexDatabase`, calling an embedder only for vectors.
public struct SemanticIndexSyncService: Sendable {
    public typealias SourceFetcher = @Sendable (SearchDomainKind, String?) async throws -> [SemanticSourceDocument]
    public typealias SlicePlanner = @Sendable (SearchDomainKind, String?) async throws -> SemanticSlicePlan
    public typealias BatchEmbedder = @Sendable ([String]) async throws -> EmbeddedTextBatch

    /// The most texts one embedder call carries, keeping all 8 concurrent Neural Engine slots and best-fit bins busy.
    static let embeddingBatchSize = 128

    public let databaseURL: URL
    public let planSlice: SlicePlanner
    public let embedTexts: BatchEmbedder

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        fetchDocuments: @escaping SourceFetcher,
        embedTexts: @escaping BatchEmbedder
    ) {
        self.databaseURL = databaseURL
        self.embedTexts = embedTexts
        self.planSlice = { domain, account in
            let fetched = try await fetchDocuments(domain, account)
            let active: Set<String>? = domain == .messages ? nil : Set(fetched.map(\.sourceID))
            return SemanticSlicePlan(
                streamPages: { consume in try await consume(fetched) },
                activeSourceIDs: { active },
                replaceWindowStart: { _ in Int64.min }
            )
        }
    }

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        planSlice: @escaping SlicePlanner, embedTexts: @escaping BatchEmbedder
    ) {
        self.databaseURL = databaseURL; self.planSlice = planSlice; self.embedTexts = embedTexts
    }

    public func sync(
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        scopeToken: String? = nil,
        scopeDocument: ScopeFileDocument? = nil,
        registry: DomainRegistry = .shared,
        rebuildFirst: Bool = false,
        allowPermissionSkip: Bool? = nil,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) async throws -> SearchIndexStatus {
        let slices = try SemanticIndexScope.resolve(
            requestedDomains: requestedDomains,
            defaultDomains: SearchDomainKind.defaultSyncDomains,
            requestedAccount: requestedAccount,
            caller: SemanticIndexCaller(scopeToken: scopeToken, scopeDocument: scopeDocument, registry: registry)
        )
        let processLock = try await SyncProcessLock.acquire(for: databaseURL)
        defer { processLock.release() }
        let writer = try IndexWriter(url: databaseURL, allowSchemaReset: scopeToken == nil)
        if rebuildFirst {
            let fullReset = requestedDomains == nil && requestedAccount == nil && scopeToken == nil
            try await writer.resetSlices(slices, fullReset: fullReset)
        }
        let stamp = SemanticIndexDatabase.timestamp(now)
        let canSkip = allowPermissionSkip ?? (requestedDomains == nil)
        var skippedWarnings: [String] = []
        var firstSkippedError: SmithError?
        var completedSlices = 0

        for slice in slices {
            for account in slice.accounts.map({ $0.map(Optional.some) }) ?? [nil] {
                if slice.domain != .mail, let account,
                   account.caseInsensitiveCompare("default") != .orderedSame { continue }
                do {
                    try await syncOneSlice(domain: slice.domain, account: account, stamp: stamp, writer: writer)
                    completedSlices += 1
                } catch let error as SmithError where canSkip && Self.isSkippableOnDefaultSync(error) {
                    if firstSkippedError == nil { firstSkippedError = error }
                    skippedWarnings.append("Skipped \(slice.domain.rawValue): \(error.message)")
                }
            }
        }
        if completedSlices == 0, let firstSkippedError {
            try? await writer.checkpoint()
            throw firstSkippedError
        }
        if completedSlices > 0 { try await writer.markSynced(stamp) }
        try await writer.checkpoint()
        let status = try SemanticIndexDatabase.inspectStatus(
            at: databaseURL, now: now, staleAfterHours: staleAfterHours, scope: scopeToken == nil ? nil : slices
        )
        let combinedWarning = ([status.warning] + skippedWarnings).compactMap { $0 }.joined(separator: " ")
        return SearchIndexStatus(
            present: status.present, path: status.path, vectorSpaceId: status.vectorSpaceId,
            syncedAt: status.syncedAt, domainCounts: status.domainCounts, totalVectors: status.totalVectors,
            stale: status.stale, warning: combinedWarning.isEmpty ? nil : combinedWarning
        )
    }

    private func syncOneSlice(
        domain: SearchDomainKind, account: String?, stamp: String, writer: IndexWriter
    ) async throws {
        let plan = try await planSlice(domain, account)
        try await streamPrefetched(plan: plan) { rawPage in
            let page = SyncPage(domain: domain, account: account, documents: rawPage)
            try await embedChanged(in: page, writer: writer)
            try await writer.finishPage(page, replaceWindowStart: plan.replaceWindowStart)
        }
        try await writer.finishSlice(domain: domain, account: account, plan: plan, stamp: stamp)
    }

    /// Runs `plan.streamPages` one page ahead of `consume` so source reads overlap Neural Engine embedding.
    private func streamPrefetched(
        plan: SemanticSlicePlan,
        consume: ([SemanticSourceDocument]) async throws -> Void
    ) async throws {
        let channel = PagePrefetchChannel()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await plan.streamPages { rawPage in try await channel.send(rawPage) }
                    await channel.finish()
                } catch {
                    await channel.fail(error)
                }
            }
            do {
                while let rawPage = try await channel.next() {
                    try await consume(rawPage)
                }
                try await group.waitForAll()
            } catch {
                await channel.cancel()
                group.cancelAll()
                _ = try? await group.next()
                throw error
            }
        }
    }

    private func embedChanged(in page: SyncPage, writer: IndexWriter) async throws {
        guard !page.documents.isEmpty else { return }
        let pending = try await writer.beginPage(page)
        var start = 0
        while start < pending.count {
            let chunk = Array(pending[start..<min(start + Self.embeddingBatchSize, pending.count)])
            start += chunk.count
            let batch = try await embedTexts(chunk.map(\.canonicalPrefixedText))
            guard batch.vectors.count == chunk.count,
                  batch.vectors.allSatisfy({ $0.count == SemanticVectorSpace.dimension }) else {
                throw SmithError(
                    code: "search_embedding_invalid",
                    message: "The embedder did not return one "
                        + "\(SemanticVectorSpace.dimension)-dimension vector per text.",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: true
                )
            }
            try await writer.store(chunk, batch: batch)
        }
    }

    private static func isSkippableOnDefaultSync(_ error: SmithError) -> Bool {
        if error.exitCode == .permissionOrGuardBlocked { return true }
        return ["not_configured", "mail_store_not_found", "photos_library_not_found"].contains(error.code)
    }
}

/// Holds one open `SemanticIndexDatabase` handle (with cached prepared statements and WAL) across a `sync()` run.
private actor IndexWriter {
    private let database: SemanticIndexDatabase
    init(url: URL, allowSchemaReset: Bool) throws {
        database = try SemanticIndexDatabase(url: url, allowSchemaReset: allowSchemaReset)
        try database.ensureTextCompletenessColumn()
    }

    func resetSlices(_ slices: [SemanticIndexScopeSlice], fullReset: Bool) throws {
        if fullReset {
            try database.rebuild()
        } else {
            let filter = SemanticIndexScope.sqlFilter(slices)
            try database.run("DELETE FROM index_items AS i WHERE \(filter.sql)", filter.bindings)
        }
    }

    func beginPage(_ page: SyncPage) throws -> [SemanticSourceDocument] {
        try page.beginWrite(in: database)
    }
    func store(_ chunk: [SemanticSourceDocument], batch: EmbeddedTextBatch) throws {
        try SyncPage.store(chunk, batch: batch, in: database)
    }

    func finishPage(_ page: SyncPage, replaceWindowStart: SemanticSlicePlan.ReplacementStart?) throws {
        try page.finishWrite(in: database, replaceWindowStart: replaceWindowStart)
    }

    func finishSlice(domain: SearchDomainKind, account: String?, plan: SemanticSlicePlan, stamp: String) throws {
        if let activeIDs = plan.activeSourceIDs?() {
            try SyncPage.removeDisappearedSources(domain: domain, account: account, activeIDs: activeIDs, in: database)
        }
        for sourceID in plan.removeSourceIDs?() ?? [] {
            try database.deleteSource(domain: domain, accountScope: account ?? "default", sourceID: sourceID)
        }
        for sourceID in plan.emptyWindowSourceIDs?() ?? [] {
            if let start = plan.replaceWindowStart?(sourceID), start > Int64.min {
                try database.deleteSourceWindow(
                    domain: domain, accountScope: account ?? "default", sourceID: sourceID, from: start
                )
            }
        }
        for (key, value) in plan.commitMetadata?() ?? [:] { try database.setMeta(key, value) }
        let watermark = (["synced_at", domain.rawValue] + (account.map { [$0] } ?? [])).joined(separator: ":")
        try database.setMeta(watermark, stamp)
    }

    func markSynced(_ stamp: String) throws { try database.setMeta("synced_at", stamp) }
    func checkpoint() throws { try database.checkpointWAL() }
}

/// Single-slot async handoff so the producer fetches page `N + 1` while the consumer embeds page `N`.
private actor PagePrefetchChannel {
    private var buffered: [SemanticSourceDocument]?
    private var terminal: Result<Void, any Error>?
    private var cancelled = false
    private var waitingSender: CheckedContinuation<Void, any Error>?
    private var waitingReceiver: CheckedContinuation<[SemanticSourceDocument]?, any Error>?

    func send(_ page: [SemanticSourceDocument]) async throws {
        if cancelled { throw CancellationError() }
        while buffered != nil && !cancelled {
            try await withCheckedThrowingContinuation { waitingSender = $0 }
        }
        if cancelled { throw CancellationError() }
        if let receiver = waitingReceiver {
            waitingReceiver = nil
            receiver.resume(returning: page)
            return
        }
        buffered = page
    }

    func next() async throws -> [SemanticSourceDocument]? {
        if cancelled { return nil }
        if let page = buffered {
            buffered = nil
            defer { waitingSender?.resume(); waitingSender = nil }
            return page
        }
        if let terminal {
            if case let .failure(error) = terminal { throw error }
            return nil
        }
        return try await withCheckedThrowingContinuation { waitingReceiver = $0 }
    }

    func finish() {
        guard terminal == nil else { return }
        terminal = .success(())
        if let receiver = waitingReceiver {
            waitingReceiver = nil
            if let page = buffered {
                buffered = nil
                receiver.resume(returning: page)
            } else {
                receiver.resume(returning: nil)
            }
        }
    }

    func fail(_ error: any Error) {
        guard terminal == nil else { return }
        buffered = nil
        terminal = .failure(error)
        defer { waitingReceiver = nil }
        waitingReceiver?.resume(throwing: error)
    }

    func cancel() {
        cancelled = true
        buffered = nil
        waitingSender?.resume(throwing: CancellationError())
        waitingSender = nil
        waitingReceiver?.resume(returning: nil)
        waitingReceiver = nil
    }
}

/// Cross-process advisory lock serializing sync, rebuild, and media ingestion per Semantic Index file so
/// concurrent runs never interleave source planning, pruning, or incremental cursor publication.
final class SyncProcessLock: @unchecked Sendable {
    private var descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    static func acquire(for indexURL: URL) async throws -> SyncProcessLock {
        let dir = indexURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let lockPath = indexURL.path + ".sync.lock"
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw SmithError(
                code: "search_index_busy", message: "Could not open Semantic Index sync lock.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        guard fchmod(descriptor, 0o600) == 0 else {
            close(descriptor)
            throw SmithError(
                code: "search_index_busy", message: "Could not secure Semantic Index sync lock permissions.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            if err == EINTR { continue }
            if err == EWOULDBLOCK || err == EAGAIN {
                do {
                    try await Task.sleep(for: .milliseconds(25))
                } catch {
                    close(descriptor)
                    throw error
                }
                continue
            }
            close(descriptor)
            throw SmithError(
                code: "search_index_busy", message: "Could not lock the Semantic Index for sync.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        return SyncProcessLock(descriptor: descriptor)
    }

    func release() {
        guard descriptor >= 0 else { return }
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }
}
