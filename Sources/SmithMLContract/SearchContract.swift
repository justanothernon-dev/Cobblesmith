import ArgumentParser
import CryptoKit
import Foundation
import SmithCore

/// Domains participating in the zero-plaintext cross-domain Semantic Index.
public enum SearchDomainKind: String, Codable, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
    case mail
    case messages
    case memos
    case photos
    case calendar
    case reminders
    case contacts

    /// Domains indexed by default when `--domain` is omitted.
    public static let defaultSyncDomains: [Self] = Self.allCases
}

/// Canonical prefixes and vector space naming for `EmbeddingGemma 2` Text in the Semantic Index.
public enum SemanticVectorSpace {
    public static let dimension = 768
    public static let queryPrefix = "task: search result | query: "

    public static func formatQuery(_ query: String) -> String {
        queryPrefix + query
    }

    public static func formatDocument(title: String?, text: String) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleToken = trimmed.isEmpty ? "none" : trimmed
        return "title: \(titleToken) | text: \(text)"
    }

    /// Derived from the live prompt formatters, so changing either prefix changes every `vector_space_id`.
    public static var prefixHash: String {
        let descriptor = "doc=" + formatDocument(title: "<title-or-none>", text: "") + "\nquery=" + formatQuery("")
        return SHA256.hash(data: Data(descriptor.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public static func id(modelRevision: String) -> String {
        "\(modelRevision):\(dimension):\(prefixHash)"
    }
}

/// Flat singleton status emitted by `cobble search index status|sync|rebuild`.
public struct SearchIndexStatus: Codable, Sendable, Equatable {
    public let present: Bool
    public let path: String
    public let vectorSpaceId: String?
    public let syncedAt: String?
    public let domainCounts: [String: Int]
    public let totalVectors: Int
    public let stale: Bool
    public let warning: String?

    public init(
        present: Bool,
        path: String,
        vectorSpaceId: String? = nil,
        syncedAt: String? = nil,
        domainCounts: [String: Int] = [:],
        totalVectors: Int = 0,
        stale: Bool = false,
        warning: String? = nil
    ) {
        self.present = present
        self.path = path
        self.vectorSpaceId = vectorSpaceId
        self.syncedAt = syncedAt
        self.domainCounts = domainCounts
        self.totalVectors = totalVectors
        self.stale = stale
        self.warning = warning
    }
}

/// One hydrated cross-domain match returned by `cobble search`.
package struct SearchResultItem: Codable, Sendable, Equatable {
    package let domain: String
    package let account: String?
    package let id: String
    package let score: Double
    /// The classifier's "yes" probability, present only when `--rerank` succeeded.
    package var rerankScore: Double?
    package let spanStart: String?
    package let spanEnd: String?
    package let item: JSONValue

    package init(
        domain: String,
        account: String? = nil,
        id: String,
        score: Double,
        spanStart: String? = nil,
        spanEnd: String? = nil,
        item: JSONValue
    ) {
        self.domain = domain
        self.account = account
        self.id = id
        self.score = score
        self.spanStart = spanStart
        self.spanEnd = spanEnd
        self.item = item
    }
}
