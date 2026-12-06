import Foundation

/// Unified output detail level across CLI commands (`--view summary|full`).
public enum OutputView: String, Codable, Sendable, Equatable, CaseIterable {
    case summary
    case full
}

/// Shared line-1 run outcome metadata emitted before `"results":[` when non-default.
public struct SmithOutcome: Codable, Sendable, Equatable {
    public var nextCursor: String?
    public var warnings: [String]?
    public var total: Int?
    public var dryRun: Bool?

    public init(
        nextCursor: String? = nil,
        warnings: [String]? = nil,
        total: Int? = nil,
        dryRun: Bool? = nil
    ) {
        self.nextCursor = nextCursor
        if let warnings, !warnings.isEmpty {
            self.warnings = warnings
        } else {
            self.warnings = nil
        }
        self.total = total
        self.dryRun = dryRun == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case nextCursor
        case warnings
        case total
        case dryRun
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(nextCursor, forKey: .nextCursor)
        if let warnings, !warnings.isEmpty {
            try container.encode(warnings, forKey: .warnings)
        }
        try container.encodeIfPresent(total, forKey: .total)
        if dryRun == true {
            try container.encode(true, forKey: .dryRun)
        }
    }
}

/// Marker protocol for optional domain-specific line-1 keys merged beside `SmithOutcome`.
public protocol SmithDomainOutcomeExtras: Encodable, Sendable, Equatable {}

/// Default empty extras for commands that emit no domain-specific line-1 keys.
public struct EmptyOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    public init() {}
}

/// Typed page returned by list, lookup, and write domain facades for rendering via `SmithRenderer`.
public struct SmithPage<Extras: SmithDomainOutcomeExtras, Item: Encodable & Sendable>: Sendable {
    public let outcome: SmithOutcome
    public let extras: Extras
    public let results: [Item]
    public let hasBatchPartialFailure: Bool

    public init(
        outcome: SmithOutcome = SmithOutcome(),
        extras: Extras,
        results: [Item],
        hasBatchPartialFailure: Bool = false
    ) {
        self.outcome = outcome
        self.extras = extras
        self.results = results
        self.hasBatchPartialFailure = hasBatchPartialFailure
    }

    public init(
        outcome: SmithOutcome = SmithOutcome(),
        results: [Item],
        hasBatchPartialFailure: Bool = false
    ) where Extras == EmptyOutcomeExtras {
        self.outcome = outcome
        self.extras = EmptyOutcomeExtras()
        self.results = results
        self.hasBatchPartialFailure = hasBatchPartialFailure
    }

    /// Single exit-code owner: batch partial failures exit `5`, clean and coverage-gap reads exit `0`.
    public var resolvedExitCode: SmithExitCode {
        hasBatchPartialFailure ? .runtimeOrUncertainFailure : .success
    }
}

/// Uniform rendering hook allowing locked acceptance tests to render domain pages via `SmithRenderer`.
public protocol SmithRenderablePage: Sendable {
    func renderOutcomePage() throws -> PermissionHostOneShotResult
}

extension SmithPage: SmithRenderablePage {
    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        try SmithRenderer.renderList(self)
    }
}
