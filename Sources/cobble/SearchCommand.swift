import ArgumentParser
import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract

extension CommandRoute {
    /// A cross-domain search command in the caller's process. It applies the caller's Scope Token to its own
    /// domains and accounts, so `CommandScope` lets a token holder run it.
    static func scopedSearch(_ body: @escaping () async throws -> PermissionHostOneShotResult) -> CommandRoute {
        var route = CommandRoute.local { _, _ in try await body() }
        route.enforcesScopeItself = true
        return route
    }
}

/// `cobble search`: meaning-based search across domains over the zero-plaintext Semantic Index. The index
/// and its Scope Token filtering live in `cobble`; only the vectors come from `cobble-ml` through `MLBridge`,
/// and every result is read live through the Permission Host.
struct SearchCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Search Emails, Conversations, Voice Memos, and Media Assets by meaning.",
        discussion: "Run cobble search index sync first. Example: cobble search \"dentist receipt\" --domain mail",
        subcommands: [Query.self, SearchIndexCLI.self],
        defaultSubcommand: Query.self
    )

    struct DomainOption: ParsableArguments {
        @Option(help: "Comma-separated domains: mail, messages, memos, photos.")
        var domain: String?

        /// `nil` when `--domain` was left out, so each command applies its own default.
        var domains: [SearchDomainKind]? {
            get throws {
                guard let domain else { return nil }
                let names = domain.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                let parsed = names.compactMap(SearchDomainKind.init(rawValue:))
                guard !parsed.isEmpty, parsed.count == names.count else {
                    throw ValidationError("--domain takes a comma-separated list of mail, messages, memos, photos.")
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
        @Argument(help: "What to look for, in plain words.") var query: String

        func validate() throws {
            guard limit > 0 else { throw ValidationError("Pass a positive --limit.") }
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError("Pass a search query.")
            }
        }

        var route: CommandRoute {
            .scopedSearch {
                let sources = SearchHostSources()
                let service = SemanticIndexQueryService(
                    embedQuery: { try await MLBridge.embedTexts([$0]) },
                    hydrate: { try await sources.hydrate($0) }
                )
                return try renderPage(try await service.search(
                    query: query,
                    requestedDomains: try domainOption.domains,
                    requestedAccount: account,
                    limit: limit,
                    scopeToken: ScopeToken.fromEnvironment(),
                    staleAfterHours: try SearchSettings.staleAfterHours()
                ))
            }
        }
    }

    static func sync(
        domains: [SearchDomainKind]?, account: String?, rebuildFirst: Bool
    ) async throws -> SearchIndexStatus {
        let sources = SearchHostSources()
        return try await SemanticIndexSyncService(
            fetchDocuments: { try await sources.documents(in: $0, account: $1) },
            embedTexts: { try await MLBridge.embedTexts($0) }
        ).sync(
            requestedDomains: domains,
            requestedAccount: account,
            scopeToken: ScopeToken.fromEnvironment(),
            rebuildFirst: rebuildFirst,
            staleAfterHours: try SearchSettings.staleAfterHours()
        )
    }
}

/// `cobble search index`: the lifecycle of the local Semantic Index.
struct SearchIndexCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index", abstract: "Manage the local Semantic Index.",
        subcommands: [Status.self, Sync.self, Rebuild.self]
    )

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Report the index without changing it or loading a model."
        )
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .scopedSearch {
                // A Scope Token sees counts for its own domains and accounts only.
                let scope = try ScopeToken.fromEnvironment().map { token in
                    try SemanticIndexScope.resolve(
                        requestedDomains: nil, defaultDomains: SearchDomainKind.allCases,
                        requestedAccount: nil, caller: SemanticIndexCaller(scopeToken: token)
                    )
                }
                return try renderSingleton(SemanticIndexDatabase.inspectStatus(
                    at: SemanticIndexDatabase.defaultURL(), now: Date(),
                    staleAfterHours: try SearchSettings.staleAfterHours(), scope: scope
                ))
            }
        }
    }

    struct Sync: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Index new and changed items; mail, messages and memos unless --domain says otherwise."
        )
        @OptionGroup var options: CobbleOptions
        @OptionGroup var domainOption: SearchCLI.DomainOption
        @Option(help: "Only this account, such as a Mail Account alias.") var account: String?

        var route: CommandRoute {
            .scopedSearch {
                try renderSingleton(try await SearchCLI.sync(
                    domains: try domainOption.domains, account: account, rebuildFirst: false
                ))
            }
        }
    }

    /// Owner-only: a plain local route, so a Scope Token cannot wipe the shared index.
    struct Rebuild: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Delete the indexed vectors and build them again."
        )
        @OptionGroup var options: CobbleOptions
        @OptionGroup var domainOption: SearchCLI.DomainOption

        var route: CommandRoute {
            .local { _, _ in
                try renderSingleton(try await SearchCLI.sync(
                    domains: try domainOption.domains, account: nil, rebuildFirst: true
                ))
            }
        }
    }
}

/// `ml.searchStaleAfterHours` in `~/.config/cobble/config.json`: how old a sync may be before search warns.
enum SearchSettings {
    static func staleAfterHours(config: SmithConfig? = nil) throws -> Int {
        struct Settings: Decodable { let searchStaleAfterHours: Int? }
        let configured = try (config ?? SmithConfigLoader.load())
            .domainConfig(Settings.self, for: "ml")?.searchStaleAfterHours
        guard let configured, configured > 0 else { return SemanticIndexDatabase.defaultStaleAfterHours }
        return configured
    }
}
