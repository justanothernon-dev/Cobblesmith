import Foundation
import SmithCore
import SmithMLContract

/// Ephemeral source record passed into `SemanticIndexSyncService` for embedding; its plaintext is never persisted.
public struct SemanticSourceDocument: Sendable, Equatable {
    public let domain: SearchDomainKind
    public let accountScope: String
    public let sourceID: String
    public let updatedAt: Int64
    public let title: String?
    public let text: String

    public init(
        domain: SearchDomainKind,
        accountScope: String = "default",
        sourceID: String,
        updatedAt: Int64,
        title: String? = nil,
        text: String
    ) {
        self.domain = domain
        self.accountScope = accountScope
        self.sourceID = sourceID
        self.updatedAt = updatedAt
        self.title = title
        self.text = text
    }

    public var itemKey: String {
        "\(domain.rawValue):\(accountScope):\(sourceID)"
    }

    public var canonicalPrefixedText: String {
        SemanticVectorSpace.formatDocument(title: title, text: text)
    }
}

/// Candidate row returned from SQL + `vDSP_dotpr` ranking before live Permission Host hydration.
public struct SemanticHydrationCandidate: Sendable, Equatable {
    public let itemKey: String
    public let domain: SearchDomainKind
    public let accountScope: String
    public let sourceID: String
    public let score: Double

    public init(
        itemKey: String,
        domain: SearchDomainKind,
        accountScope: String,
        sourceID: String,
        score: Double
    ) {
        self.itemKey = itemKey
        self.domain = domain
        self.accountScope = accountScope
        self.sourceID = sourceID
        self.score = score
    }
}

/// Outcome of hydrating one candidate record live through the Permission Host under the caller's Scope Token.
package enum SemanticHydrationOutcome: Sendable, Equatable {
    case found(JSONValue)
    case notFound
    case denied
}
