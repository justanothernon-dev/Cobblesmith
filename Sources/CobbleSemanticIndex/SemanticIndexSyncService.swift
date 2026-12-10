import AsyncAlgorithms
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
    /// Loads the exact-word key; `nil` leaves exact-word matching off and stores no keyed tokens.
    public let lexicalKey: SemanticLexicalKey.Provider?

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        fetchDocuments: @escaping SourceFetcher,
        embedTexts: @escaping BatchEmbedder,
        lexicalKey: SemanticLexicalKey.Provider? = nil
    ) {
        self.databaseURL = databaseURL
        self.embedTexts = embedTexts
        self.lexicalKey = lexicalKey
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
        planSlice: @escaping SlicePlanner, embedTexts: @escaping BatchEmbedder,
        lexicalKey: SemanticLexicalKey.Provider? = nil
    ) {
        self.databaseURL = databaseURL; self.planSlice = planSlice; self.embedTexts = embedTexts
        self.lexicalKey = lexicalKey
    }

    public func sync(
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        rebuildFirst: Bool = false,
        allowPermissionSkip: Bool? = nil,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) async throws -> SearchIndexStatus {
        let slices = SemanticIndexScope.resolve(
            requestedDomains: requestedDomains, defaultDomains: SearchDomainKind.defaultSyncDomains,
            requestedAccount: requestedAccount
        )
        let processLock = try await SyncProcessLock.acquire(for: databaseURL)
        defer { processLock.release() }
        try Task.checkCancellation()
        let isScoped = requestedDomains != nil || requestedAccount != nil
        let fullReset = rebuildFirst && !isScoped
        // Resolve the key before any writer opens: a locked Keychain must leave a v3 or v4 index untouched.
        let key = try Self.preflightLexicalKey(lexicalKey, indexURL: databaseURL, intentionalRebuild: fullReset)
        try Self.guardScopedSchemaUpgrade(isScoped: isScoped, indexURL: databaseURL)
        try Task.checkCancellation()
        let writer = try IndexWriter(url: databaseURL, allowSchemaReset: !isScoped, lexicalKey: key)
        if rebuildFirst {
            try await writer.resetSlices(slices, fullReset: fullReset)
        }
        try await writer.stampLexicalKey()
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
            at: databaseURL, now: now, staleAfterHours: staleAfterHours, scope: nil
        )
        let combinedWarning = ([status.warning] + skippedWarnings).compactMap { $0 }.joined(separator: " ")
        return SearchIndexStatus(
            present: status.present, path: status.path, vectorSpaceId: status.vectorSpaceId,
            syncedAt: status.syncedAt, domainCounts: status.domainCounts, totalVectors: status.totalVectors,
            stale: status.stale, warning: combinedWarning.isEmpty ? nil : combinedWarning
        )
    }

    /// Checks the key against the index's `lexical_key_check` without writing anything. First use and a full
    /// `rebuild` may create the key; otherwise a missing or different key fails with rebuild remediation.
    static func preflightLexicalKey(
        _ provider: SemanticLexicalKey.Provider?, indexURL: URL, intentionalRebuild: Bool
    ) throws -> SemanticLexicalKey? {
        let version = try SemanticIndexDatabase.readMetaValue("schema_version", at: indexURL)
        let stored = version == SemanticIndexDatabase.schemaVersion
            ? try SemanticIndexDatabase.readMetaValue(SemanticIndexDatabase.lexicalKeyCheckMeta, at: indexURL)
            : nil
        guard let provider else {
            if !intentionalRebuild, stored != nil { throw SemanticLexicalKey.mismatchError }
            return nil
        }
        let stampsNewCheck = intentionalRebuild || stored == nil
        guard let key = try provider(stampsNewCheck) else { throw SemanticLexicalKey.mismatchError }
        if !stampsNewCheck, key.check != stored { throw SemanticLexicalKey.mismatchError }
        return key
    }

    private static func guardScopedSchemaUpgrade(isScoped: Bool, indexURL: URL) throws {
        guard isScoped, let stored = try SemanticIndexDatabase.readMetaValue("schema_version", at: indexURL),
              stored != SemanticIndexDatabase.schemaVersion else { return }
        throw SmithError(
            code: "search_index_schema_mismatch",
            message: "The Semantic Index uses schema \(stored); upgrading to schema "
                + "\(SemanticIndexDatabase.schemaVersion) replaces all domains and cannot run scoped.",
            exitCode: .usageError,
            remediation: "Run cobble search index rebuild (add --include-media to restore audio/image coverage)."
        )
    }

    private func syncOneSlice(
        domain: SearchDomainKind, account: String?, stamp: String, writer: IndexWriter
    ) async throws {
        let plan = try await planSlice(domain, account)
        let failure = PrefetchFailure()
        try await streamPrefetched(plan: plan, failure: failure) { rawPage in
            let page = SyncPage(domain: domain, account: account, documents: rawPage)
            try await embedChanged(in: page, writer: writer, failure: failure)
            try await writer.finishPage(page, replaceWindowStart: plan.replaceWindowStart, failure: failure)
        }
        // Reached only when every page committed, so an incomplete slice never publishes cursors or prunes.
        try await writer.finishSlice(domain: domain, account: account, plan: plan, stamp: stamp, failure: failure)
    }

    /// Runs `plan.streamPages` one page ahead of `consume` so source reads overlap Neural Engine embedding.
    /// Either side's failure cancels the other; pages already committed stay committed.
    private func streamPrefetched(
        plan: SemanticSlicePlan,
        failure: PrefetchFailure,
        consume: @escaping @Sendable ([SemanticSourceDocument]) async throws -> Void
    ) async throws {
        let channel = AsyncThrowingChannel<[SemanticSourceDocument], any Error>()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    try await plan.streamPages { rawPage in
                        try failure.check()
                        await channel.send(rawPage)
                        try failure.check()
                        try Task.checkCancellation()
                    }
                    channel.finish()
                } catch {
                    failure.record(error)
                    channel.fail(error)
                    throw error
                }
            }
            group.addTask {
                do {
                    for try await rawPage in channel.buffer(policy: .bounded(1)) {
                        try failure.check()
                        try Task.checkCancellation()
                        try await consume(rawPage)
                    }
                    try failure.check()
                    try Task.checkCancellation()
                } catch {
                    failure.record(error)
                    channel.finish()
                    throw error
                }
            }
            do {
                while try await group.next() != nil {}
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private func embedChanged(in page: SyncPage, writer: IndexWriter, failure: PrefetchFailure) async throws {
        guard !page.documents.isEmpty else { return }
        let pending = try await writer.beginPage(page, failure: failure)
        var start = 0
        while start < pending.count {
            let chunk = Array(pending[start..<min(start + Self.embeddingBatchSize, pending.count)])
            start += chunk.count
            try failure.check()
            try Task.checkCancellation()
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
            try await writer.store(chunk, batch: batch, failure: failure)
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
    private let lexicalKey: SemanticLexicalKey?

    init(url: URL, allowSchemaReset: Bool, lexicalKey: SemanticLexicalKey?) throws {
        database = try SemanticIndexDatabase(url: url, allowSchemaReset: allowSchemaReset)
        self.lexicalKey = lexicalKey
    }

    /// Records which key the keyed tokens are built with, after any v3 recreation or full rebuild.
    func stampLexicalKey() throws {
        try Task.checkCancellation()
        guard let lexicalKey else { return }
        try database.setMeta(SemanticIndexDatabase.lexicalKeyCheckMeta, lexicalKey.check)
    }

    func resetSlices(_ slices: [SemanticIndexScopeSlice], fullReset: Bool) throws {
        try Task.checkCancellation()
        if fullReset {
            try database.rebuild()
        } else {
            let filter = SemanticIndexScope.sqlFilter(slices)
            try database.run("DELETE FROM index_items AS i WHERE \(filter.sql)", filter.bindings)
        }
    }

    func beginPage(_ page: SyncPage, failure: PrefetchFailure) throws -> [SemanticSourceDocument] {
        try failure.check(); try Task.checkCancellation()
        return try page.beginWrite(in: database)
    }
    func store(_ chunk: [SemanticSourceDocument], batch: EmbeddedTextBatch, failure: PrefetchFailure) throws {
        try failure.check(); try Task.checkCancellation()
        try SyncPage.store(chunk, batch: batch, in: database, lexicalKey: lexicalKey)
    }

    func finishPage(
        _ page: SyncPage, replaceWindowStart: SemanticSlicePlan.ReplacementStart?, failure: PrefetchFailure
    ) throws {
        try failure.check(); try Task.checkCancellation()
        try page.finishWrite(in: database, replaceWindowStart: replaceWindowStart)
    }

    func finishSlice(
        domain: SearchDomainKind, account: String?, plan: SemanticSlicePlan, stamp: String, failure: PrefetchFailure
    ) throws {
        try failure.check(); try Task.checkCancellation()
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

    func markSynced(_ stamp: String) throws {
        try Task.checkCancellation()
        try database.setMeta("synced_at", stamp)
    }
    func checkpoint() throws { try database.checkpointWAL() }
}

/// The first failure of either prefetch side. The consumer checks it before it embeds or commits each page, so a
/// failed source read never publishes a buffered page; the producer checks it around each send.
final class PrefetchFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var failure: (any Error)?

    func record(_ error: any Error) {
        lock.withLock { if failure == nil { failure = error } }
    }

    func check() throws {
        if let failure = lock.withLock({ failure }) { throw failure }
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
