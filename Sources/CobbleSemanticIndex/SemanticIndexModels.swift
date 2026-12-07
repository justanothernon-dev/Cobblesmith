import Foundation
import SmithCore
import SmithMLContract

extension SearchDomainKind {
    var tracksTextCompletion: Bool { self == .mail || self == .memos || self == .photos }
}

/// Ephemeral source slice passed into `SemanticIndexSyncService` for embedding; its plaintext is never persisted.
public struct SemanticSourceDocument: Sendable, Equatable {
    public let domain: SearchDomainKind
    public let accountScope: String
    public let sourceID: String
    public let chunkID: String
    public let spanStart: Int64?
    public let spanEnd: Int64?
    public let updatedAt: Int64
    public let title: String?
    public let text: String
    public let textComplete: Bool

    public init(
        domain: SearchDomainKind,
        accountScope: String = "default",
        sourceID: String,
        chunkID: String = "",
        spanStart: Int64? = nil,
        spanEnd: Int64? = nil,
        updatedAt: Int64,
        title: String? = nil,
        text: String,
        textComplete: Bool = true
    ) {
        self.domain = domain
        self.accountScope = accountScope
        self.sourceID = sourceID
        self.chunkID = chunkID
        self.spanStart = spanStart
        self.spanEnd = spanEnd
        self.updatedAt = updatedAt
        self.title = title
        self.text = text
        self.textComplete = textComplete
    }

    public var itemKey: String {
        let base = "\(domain.rawValue):\(accountScope):\(sourceID)"
        return chunkID.isEmpty ? base : "\(base)#\(chunkID)"
    }

    public var canonicalPrefixedText: String {
        SemanticVectorSpace.formatDocument(title: title, text: text)
    }
}

/// Streams a `(domain, account_scope)` slice in bounded document pages so full backfills never hold all text in RAM.
public struct SemanticSlicePlan: Sendable {
    public typealias PageConsumer = @Sendable ([SemanticSourceDocument]) async throws -> Void
    public typealias ReplacementStart = @Sendable (String) -> Int64

    public let streamPages: @Sendable (PageConsumer) async throws -> Void
    public let activeSourceIDs: (@Sendable () -> Set<String>?)?
    /// The start of the first slice re-read for a given Conversation ID.
    public let replaceWindowStart: ReplacementStart?
    public let commitMetadata: (@Sendable () -> [String: String])?
    /// Source IDs to delete after streaming, such as Conversations the user excluded after they were indexed.
    public let removeSourceIDs: (@Sendable () -> Set<String>)?
    /// Conversation IDs whose replacement window produced zero remaining lines (for example after retractions).
    public let emptyWindowSourceIDs: (@Sendable () -> Set<String>)?

    public init(
        streamPages: @escaping @Sendable (PageConsumer) async throws -> Void,
        activeSourceIDs: (@Sendable () -> Set<String>?)? = nil,
        replaceWindowStart: ReplacementStart? = nil,
        commitMetadata: (@Sendable () -> [String: String])? = nil,
        removeSourceIDs: (@Sendable () -> Set<String>)? = nil,
        emptyWindowSourceIDs: (@Sendable () -> Set<String>)? = nil
    ) {
        self.streamPages = streamPages
        self.activeSourceIDs = activeSourceIDs
        self.replaceWindowStart = replaceWindowStart
        self.commitMetadata = commitMetadata
        self.removeSourceIDs = removeSourceIDs
        self.emptyWindowSourceIDs = emptyWindowSourceIDs
    }
}

/// Candidate row returned from SQL + `vDSP_dotpr` ranking before live Permission Host hydration.
public struct SemanticHydrationCandidate: Sendable, Equatable {
    public let itemKey: String
    public let domain: SearchDomainKind
    public let accountScope: String
    public let sourceID: String
    public let chunkID: String
    public let spanStart: Int64?
    public let spanEnd: Int64?
    public let score: Double

    public init(
        itemKey: String,
        domain: SearchDomainKind,
        accountScope: String,
        sourceID: String,
        chunkID: String = "",
        spanStart: Int64? = nil,
        spanEnd: Int64? = nil,
        score: Double
    ) {
        self.itemKey = itemKey
        self.domain = domain
        self.accountScope = accountScope
        self.sourceID = sourceID
        self.chunkID = chunkID
        self.spanStart = spanStart
        self.spanEnd = spanEnd
        self.score = score
    }
}

/// Outcome of hydrating one candidate record live through the Permission Host under the caller's Scope Token.
package enum SemanticHydrationOutcome: Sendable, Equatable {
    case found(JSONValue)
    /// The entire source record was deleted from its Apple store (tombstone every slice of `sourceID`).
    case notFound
    /// Only this specific time slice is empty (tombstone `itemKey` alone).
    case emptySlice
    case denied
    /// A live read failed without establishing that the record or slice was deleted.
    case unavailable
}
