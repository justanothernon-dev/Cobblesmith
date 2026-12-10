import ArgumentParser
import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract

/// `cobble search`: meaning-based search across all seven Apple domains over the zero-plaintext Semantic Index.
struct SearchCLI: ParsableCommand {
    static let allDomainNames = SearchDomainKind.allCases.map(\.rawValue).joined(separator: ", ")

    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Search Emails, Conversations, Voice Memos, Media Assets, Events, Reminders, and Contact Cards.",
        discussion: "Run cobble search index sync first. Example: cobble search \"dentist receipt\" --since 90d",
        subcommands: [Query.self, SearchIndexCLI.self],
        defaultSubcommand: Query.self
    )

    struct DomainOption: ParsableArguments {
        @Option(help: "Comma-separated domains: mail, messages, memos, photos, calendar, reminders, contacts.")
        var domain: String?

        /// `nil` when `--domain` was left out, so each command applies its own default.
        var domains: [SearchDomainKind]? {
            get throws {
                guard let domain else { return nil }
                let names = domain.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                let parsed = names.compactMap(SearchDomainKind.init(rawValue:))
                guard !parsed.isEmpty, parsed.count == names.count else {
                    throw ValidationError("--domain takes a comma-separated list of \(SearchCLI.allDomainNames).")
                }
                return parsed
            }
        }

        func validate() throws { _ = try domains }
    }

    struct Query: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "query", abstract: "Rank indexed items against a query and read the best ones live."
        )

        @OptionGroup var options: CobbleOptions
        @OptionGroup var domainOption: DomainOption
        @Option(help: "Maximum results to return.") var limit = 25
        @Option(help: "Only this account, such as a Mail Account alias.") var account: String?
        @Option(help: "Include slices at or after this time (30d, 12h, 2w, YYYY-MM-DD, or ISO-8601).")
        var since: String?
        @Option(help: "Include slices at or before this time (30d, 12h, 2w, YYYY-MM-DD, or ISO-8601).")
        var before: String?
        @Flag(help: "Skip automatic incremental catch-up when the Semantic Index is older than 15 minutes.")
        var noSync = false
        @Flag(help: "Rerank top hydrated hits with Decision 3.0 mini.") var rerank = false
        @Argument(help: "What to look for, in plain words.") var query: String

        func validate() throws {
            guard limit > 0 else { throw ValidationError("Pass a positive --limit.") }
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError("Pass a search query.")
            }
            let now = Date()
            let sinceDate = try since.map { try SearchTimeParser.parseDate($0, now: now) }
            let beforeDate = try before.map { try SearchTimeParser.parseDate($0, now: now) }
            if let sinceDate, let beforeDate, sinceDate > beforeDate {
                throw ValidationError("--since must not be after --before.")
            }
        }

        var route: CommandRoute {
            .local { _, _ in
                let now = Date()
                let requestedDomains = try domainOption.domains
                let sinceEpoch = try since.map { try SearchTimeParser.epochSeconds($0, now: now) }
                let beforeEpoch = try before.map { try SearchTimeParser.epochSeconds($0, now: now) }
                var syncWarning: String?
                if !noSync {
                    syncWarning = try await Self.autoSyncIfStale(
                        requestedDomains: requestedDomains, account: account, now: now
                    )
                }
                let reranker = rerank ? try Self.reranker() : nil
                let sources = SearchHostSources()
                let service = SemanticIndexQueryService(
                    embedQuery: { try await MLBridge.embedTexts([$0]) },
                    hydrate: { try await sources.hydrate($0) },
                    lexicalKey: SearchCLI.lexicalKeyProvider(indexURL: SemanticIndexDatabase.defaultURL())
                )
                let page = try await service.search(
                    query: query,
                    requestedDomains: requestedDomains,
                    requestedAccount: account,
                    since: sinceEpoch,
                    before: beforeEpoch,
                    limit: limit,
                    now: Date(),
                    staleAfterHours: try SearchSettings.staleAfterHours(),
                    reranker: reranker
                )
                guard let syncWarning else { return try renderPage(page) }
                let warnings = [syncWarning] + (page.outcome.warnings ?? [])
                return try renderPage(SmithPage(outcome: SmithOutcome(warnings: warnings), results: page.results))
            }
        }

        private static func reranker() throws -> SearchReranker {
            SearchReranker(timeout: .seconds(try SearchSettings.rerankTimeoutSeconds())) {
                try await MLBridge.classifyYesNo(question: $0, texts: $1)
            }
        }

        /// Catches up a stale index first. Sync failures stay silent as before, except a locked or replaced
        /// exact-word key, which returns a warning while the search continues on the existing index.
        private static func autoSyncIfStale(
            requestedDomains: [SearchDomainKind]?,
            account: String?,
            now: Date
        ) async throws -> String? {
            let maxAge = try SearchSettings.autoSyncAfterMinutes()
            let indexURL = SemanticIndexDatabase.defaultURL()
            let slices = SemanticIndexScope.resolve(
                requestedDomains: requestedDomains,
                defaultDomains: SearchDomainKind.allCases,
                requestedAccount: account
            )
            let nonDefaultAccount = account.map { $0.caseInsensitiveCompare("default") != .orderedSame } ?? false
            let activeSlices = nonDefaultAccount ? slices.filter { $0.domain == .mail } : slices
            let targetDomains: [SearchDomainKind]
            if requestedDomains == nil {
                let initialized = Set(try SemanticIndexDatabase.syncedDomains(at: indexURL))
                targetDomains = activeSlices.map(\.domain).filter(initialized.contains)
            } else {
                targetDomains = activeSlices.map(\.domain)
            }
            guard !targetDomains.isEmpty, try SemanticIndexDatabase.needsAutoSync(
                domains: targetDomains, account: account, at: indexURL, now: now, maxAgeMinutes: maxAge
            ) else { return nil }
            do {
                _ = try await SearchCLI.sync(
                    domains: requestedDomains ?? targetDomains, account: account, rebuildFirst: false,
                    includeMedia: false, repairIncomplete: false, allowPermissionSkip: requestedDomains == nil
                )
            } catch let error as SmithError where error.code.hasPrefix("search_index_key_") {
                return "Skipped automatic Semantic Index catch-up: \(error.message)"
            } catch {
                return nil
            }
            return nil
        }
    }

    /// The login Keychain key, or the fixture key for an index under an alternate test home.
    static func lexicalKeyProvider(indexURL: URL) -> SemanticLexicalKey.Provider {
        SemanticLexicalKey.provider(home: SmithPaths.homeDirectoryURL(), indexURL: indexURL)
    }

    static func sync(
        domains: [SearchDomainKind]?, account: String?, rebuildFirst: Bool, includeMedia: Bool,
        repairIncomplete: Bool = true, allowPermissionSkip: Bool? = nil
    ) async throws -> SearchIndexStatus {
        let sources = SearchHostSources()
        let staleAfterHours = try SearchSettings.staleAfterHours()
        let indexURL = SemanticIndexDatabase.defaultURL()
        let syncNow = Date()
        let status = try await SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { domain, sliceAccount in
                try await sources.planSlice(
                    in: domain, account: sliceAccount, indexURL: indexURL, rebuildFirst: rebuildFirst,
                    repairIncomplete: repairIncomplete, now: syncNow
                )
            },
            embedTexts: { try await MLBridge.embedTexts($0) },
            lexicalKey: lexicalKeyProvider(indexURL: indexURL)
        ).sync(
            requestedDomains: domains,
            requestedAccount: account,
            rebuildFirst: rebuildFirst,
            allowPermissionSkip: allowPermissionSkip,
            now: syncNow,
            staleAfterHours: staleAfterHours
        )
        guard includeMedia else { return status }
        _ = try await syncMedia(domains: domains, account: account, sources: sources)
        return try SemanticIndexDatabase.inspectStatus(
            at: indexURL, now: Date(), staleAfterHours: staleAfterHours, scope: nil
        )
    }

    private static func syncMedia(
        domains: [SearchDomainKind]?, account: String?, sources: SearchHostSources
    ) async throws -> [SemanticIndexScopeSlice] {
        let slices = SemanticIndexScope.resolve(
            requestedDomains: domains, defaultDomains: SearchDomainKind.defaultSyncDomains,
            requestedAccount: account
        )
        var candidates: [SemanticMediaCandidate] = []
        for slice in slices where SearchHostSources.mediaDomains.contains(slice.domain)
            && slice.accounts.map({ $0.contains(SemanticMediaCandidate.defaultAccountScope) }) ?? true {
            candidates += try await sources.mediaCandidates(in: slice.domain)
        }
        guard !candidates.isEmpty else { return slices }
        try await MediaIngestionService(
            stageBatch: { try await sources.stageMedia($0, in: $1) },
            embedMediaBatch: { modality, files in
                try await MLBridge.embedMedia(EmbedMediaRequest(
                    modality: modality, paths: files.map(\.path)
                ))
            }
        ).ingest(candidates: candidates)
        return slices
    }
}

/// `cobble search index`: the lifecycle of the local Semantic Index.
struct SearchIndexCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index", abstract: "Manage the local Semantic Index.",
        subcommands: [Status.self, Sync.self, Rebuild.self]
    )

    static let includeMediaHelp: ArgumentHelp = """
    Also embed Voice Memos audio and Media Asset previews of the synced memos and photos domains, so items \
    with no transcript or scene labels are found by pixels or audio too. Downloads the EmbeddingGemma 2 Audio \
    and Vision models once.
    """

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Report the index without changing it or loading a model."
        )
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in
                try renderSingleton(SemanticIndexDatabase.inspectStatus(
                    at: SemanticIndexDatabase.defaultURL(), now: Date(),
                    staleAfterHours: try SearchSettings.staleAfterHours(), scope: nil
                ))
            }
        }
    }

    struct Sync: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Index new and changed items and retry incomplete text across all seven permitted domains "
                + "unless --domain says otherwise."
        )
        @OptionGroup var options: CobbleOptions
        @OptionGroup var domainOption: SearchCLI.DomainOption
        @Option(help: "Only this account, such as a Mail Account alias.") var account: String?
        @Flag(help: SearchIndexCLI.includeMediaHelp) var includeMedia = false

        var route: CommandRoute {
            .local { _, _ in
                try renderSingleton(try await SearchCLI.sync(
                    domains: try domainOption.domains, account: account, rebuildFirst: false,
                    includeMedia: includeMedia
                ))
            }
        }
    }

    struct Rebuild: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete the indexed vectors and build them again."
        )
        @OptionGroup var options: CobbleOptions
        @OptionGroup var domainOption: SearchCLI.DomainOption
        @Flag(help: SearchIndexCLI.includeMediaHelp) var includeMedia = false

        var route: CommandRoute {
            .local { _, _ in
                try renderSingleton(try await SearchCLI.sync(
                    domains: try domainOption.domains, account: nil, rebuildFirst: true, includeMedia: includeMedia
                ))
            }
        }
    }
}

/// Parses relative windows (`20m`, `12h`, `30d`, `2w`, `1y`) or ISO-8601 dates/timestamps for `--since` / `--before`.
enum SearchTimeParser {
    static func parseDate(_ raw: String, now: Date = Date()) throws -> Date {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let units: [Character: Double] = ["m": 60, "h": 3_600, "d": 86_400, "w": 604_800, "y": 365 * 86_400]
        if let unit = trimmed.last.flatMap({ units[$0] }), let count = Int(trimmed.dropLast()), count > 0 {
            let date = now.addingTimeInterval(-Double(count) * unit)
            let stamp = date.timeIntervalSince1970.rounded(.down)
            if stamp.isFinite, Int64(exactly: stamp) != nil { return date }
            throw ValidationError("Time bound '\(raw)' is out of range.")
        }
        if let date = SearchHostSources.parseDate(trimmed) {
            let stamp = date.timeIntervalSince1970.rounded(.down)
            if stamp.isFinite, Int64(exactly: stamp) != nil { return date }
        }
        throw ValidationError(
            "Time bound '\(raw)' must be a window such as 30d, 12h, or 2w, or an ISO-8601 date or timestamp."
        )
    }

    static func epochSeconds(_ raw: String, now: Date = Date()) throws -> Int64 {
        Int64(try parseDate(raw, now: now).timeIntervalSince1970.rounded(.down))
    }
}

/// `ml` settings in `~/.config/cobble/config.json` governing Semantic Index staleness and auto-sync.
enum SearchSettings {
    private struct Settings: Decodable {
        let searchStaleAfterHours: Int?
        let searchAutoSyncAfterMinutes: Int?
        let searchRerankTimeoutSeconds: Int?
        let searchExcludeConversations: [String]?
    }

    /// Conversation IDs or one-to-one Handles left out of the Semantic Index (agent threads, second numbers).
    static func excludedConversations(config: SmithConfig? = nil) throws -> [String] {
        try (config ?? SmithConfigLoader.load())
            .domainConfig(Settings.self, for: "ml")?.searchExcludeConversations ?? []
    }

    static func staleAfterHours(config: SmithConfig? = nil) throws -> Int {
        let configured = try (config ?? SmithConfigLoader.load())
            .domainConfig(Settings.self, for: "ml")?.searchStaleAfterHours
        guard let configured, configured > 0 else { return SemanticIndexDatabase.defaultStaleAfterHours }
        return configured
    }

    static func rerankTimeoutSeconds(config: SmithConfig? = nil) throws -> Int {
        let configured = try (config ?? SmithConfigLoader.load())
            .domainConfig(Settings.self, for: "ml")?.searchRerankTimeoutSeconds
        guard let configured, configured > 0 else { return SearchReranker.defaultTimeoutSeconds }
        return configured
    }

    static func autoSyncAfterMinutes(config: SmithConfig? = nil) throws -> Int {
        let configured = try (config ?? SmithConfigLoader.load())
            .domainConfig(Settings.self, for: "ml")?.searchAutoSyncAfterMinutes
        guard let configured else { return SemanticIndexDatabase.defaultAutoSyncAfterMinutes }
        return max(0, configured)
    }
}
