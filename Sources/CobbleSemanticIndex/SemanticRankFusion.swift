import Foundation
import SmithMLContract

/// One scored slice before fusion: its cosine `score` and whether every query word matched its tokens.
struct SemanticRankedSlice {
    let candidate: SemanticHydrationCandidate
    let lexicalMatch: Bool
}

/// Reciprocal-rank fusion (`k = 60`) of the meaning rank with the exact-word rank. A slice without an exact-word
/// match adds nothing, so a query no item matches by words keeps its meaning-only order. `score` stays cosine.
enum SemanticRankFusion {
    static let constant = 60.0

    private struct Fused {
        let candidate: SemanticHydrationCandidate; let denseRank: Int; let fusedScore: Double
    }

    static func fuse(_ slices: [SemanticRankedSlice]) -> [SemanticHydrationCandidate] {
        let dense = slices.sorted {
            ($1.candidate.score, $0.candidate.itemKey) < ($0.candidate.score, $1.candidate.itemKey)
        }
        guard dense.contains(where: \.lexicalMatch) else {
            var seen: Set<String> = []
            return dense.compactMap { slice in
                seen.insert(groupKey(for: slice.candidate)).inserted ? slice.candidate : nil
            }
        }
        var lexicalRank = 0
        var bestByGroup: [String: Fused] = [:]
        for (index, slice) in dense.enumerated() {
            var value = 1 / (constant + Double(index + 1))
            if slice.lexicalMatch {
                lexicalRank += 1
                value += 1 / (constant + Double(lexicalRank))
            }
            let entry = Fused(candidate: slice.candidate, denseRank: index, fusedScore: value)
            let key = groupKey(for: entry.candidate)
            if let existing = bestByGroup[key], !precedes(entry, existing) { continue }
            bestByGroup[key] = entry
        }
        return bestByGroup.values.sorted(by: precedes).map(\.candidate)
    }

    private static func groupKey(for candidate: SemanticHydrationCandidate) -> String {
        // Multi-slice whole records (Emails, Voice Memos, etc.) appear once at their best-ranked slice, while
        // distinct dated Conversation session slices remain individual candidates.
        candidate.domain == .messages
            ? candidate.itemKey
            : "\(candidate.domain.rawValue)\u{0}\(candidate.accountScope.lowercased())\u{0}\(candidate.sourceID)"
    }

    private static func precedes(_ lhs: Fused, _ rhs: Fused) -> Bool {
        lhs.fusedScore != rhs.fusedScore ? lhs.fusedScore > rhs.fusedScore : lhs.denseRank < rhs.denseRank
    }
}
