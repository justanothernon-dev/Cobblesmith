import Foundation
import SmithCore

/// Options for a read-only duplicate audit of one Photo Library.
public struct PhotosDuplicatesRequest: Sendable, Equatable {
    public let libraryPath: String?
    public let scope: PhotoAssetScope
    public let minBytes: Int64?
    public let includeHidden: Bool
    public let verifyHash: Bool
    public let includePerceptual: Bool
    public let limit: Int?
    public let all: Bool
    public let view: OutputView

    public init(
        libraryPath: String? = nil,
        scope: PhotoAssetScope = .personal,
        minBytes: Int64? = nil,
        includeHidden: Bool = false,
        verifyHash: Bool = false,
        includePerceptual: Bool = false,
        limit: Int? = nil,
        all: Bool = false,
        view: OutputView = .summary
    ) {
        self.libraryPath = libraryPath
        self.scope = scope
        self.minBytes = minBytes
        self.includeHidden = includeHidden
        self.verifyHash = verifyHash
        self.includePerceptual = includePerceptual
        self.limit = limit
        self.all = all
        self.view = view
    }

    package var hasInvalidBounds: Bool { (minBytes ?? 0) < 0 || pageLimit <= 0 }

    fileprivate var pageLimit: Int { limit ?? PhotosModelConstants.defaultPageLimit }
}

/// Evidence used to group Media Assets in a duplicate audit.
public enum PhotoDuplicatesMatchKind: String, Codable, Sendable, Equatable {
    case exact
    case sha256
    case perceptual
}

/// One keeper and its matching Media Assets, with estimated bytes in the other originals.
public struct PhotoDuplicateGroup: Codable, Sendable, Equatable {
    public let keeper: PhotoAssetSummary
    public let extras: [PhotoAssetSummary]
    public let matchKind: PhotoDuplicatesMatchKind
    public let bytesPerCopy: Int64
    public let reclaimableBytes: Int64

    fileprivate func with(view: OutputView) -> Self {
        Self(keeper: keeper.with(view: view), extras: extras.map { $0.with(view: view) }, matchKind: matchKind,
             bytesPerCopy: bytesPerCopy, reclaimableBytes: reclaimableBytes)
    }

    public init(keeper: PhotoAssetSummary, extras: [PhotoAssetSummary], matchKind: PhotoDuplicatesMatchKind,
                bytesPerCopy: Int64, reclaimableBytes: Int64) {
        self.keeper = keeper
        self.extras = extras
        self.matchKind = matchKind
        self.bytesPerCopy = bytesPerCopy
        self.reclaimableBytes = reclaimableBytes
    }

    fileprivate init(members: [DuplicateCandidate], kind: PhotoDuplicatesMatchKind) {
        let assets = members.sorted(by: DuplicateCandidate.precedes).map(\.asset)
        keeper = assets[0]
        extras = Array(assets.dropFirst())
        matchKind = kind
        bytesPerCopy = max(0, keeper.originalFileSize ?? 0)
        reclaimableBytes = extras.reduce(0) { $0 + max(0, $1.originalFileSize ?? 0) }
    }
}

extension PhotosService {
    public func duplicates(_ request: PhotosDuplicatesRequest = .init()) throws -> PhotosResult<PhotoDuplicateGroup> {
        guard !request.hasInvalidBounds else {
            throw invalidQuery("Use a nonnegative --min-bytes and a positive --limit.")
        }
        return try read(libraryPath: request.libraryPath, command: "photos duplicates") { catalog, _ in
            try catalog.duplicateCandidates(request)
        } finish: { candidates, library in
            DuplicateAudit(candidates: candidates).page(for: request, library: library)
        }
    }
}

private extension PhotosCatalog {
    func duplicateCandidates(_ request: PhotosDuplicatesRequest) throws -> [DuplicateCandidate] {
        let columns = try store.columns(in: "ZASSET")
        let perceptual = request.includePerceptual && columns.contains("ZDUPLICATEPERCEPTUALMATCHINGALBUM")
            ? "a.ZDUPLICATEPERCEPTUALMATCHINGALBUM" : "NULL"
        let directory = request.verifyHash && columns.contains("ZDIRECTORY") ? "a.ZDIRECTORY" : "NULL"
        var filter = PhotoFilter()
        filter.addScope(request.scope, schema: schema)
        filter.addSize(minBytes: request.minBytes)
        if !request.includeHidden { filter.add("a.ZHIDDEN = 0") }
        let size = PhotosModelConstants.originalFileSize
        filter.add("(\(size) > 0 OR \(perceptual) > 0)")
        let sql = """
            WITH matches AS (
                SELECT a.Z_PK, \(perceptual) AS perceptual,
                       CASE WHEN \(size) > 0 AND count(*) OVER bucket > 1
                            THEN min(a.Z_PK) OVER bucket END AS exactBucket
                FROM ZASSET a LEFT JOIN ZADDITIONALASSETATTRIBUTES x ON x.Z_PK = a.ZADDITIONALATTRIBUTES
                WHERE \(filter.sql)
                WINDOW bucket AS (PARTITION BY \(size), a.ZKIND, a.ZWIDTH, a.ZHEIGHT)
            )
            \(assetProjection), matches.perceptual, matches.exactBucket, \(directory) AS directory,
                EXISTS (
                    SELECT 1 FROM \(schema.albumTable) j
                    JOIN ZGENERICALBUM g ON g.Z_PK = j.\(schema.albumColumn)
                    WHERE j.Z_3ASSETS = a.Z_PK AND g.ZKIND = 2 AND g.ZTRASHEDSTATE = 0
                ) AS inUserAlbum
            \(assetJoins)
            JOIN matches ON matches.Z_PK = a.Z_PK
            WHERE matches.exactBucket IS NOT NULL OR matches.perceptual > 0
            """
        return try store.rows(sql, filter.arguments, map: DuplicateCandidate.init)
    }
}

private struct DuplicateCandidate {
    let asset: PhotoAssetSummary
    let exactBucket: Int64?
    let addedDate: Double?
    let inUserAlbum: Bool
    let directory: String?
    let perceptualAlbum: Int64?

    init(_ row: PhotoSQLRow) throws {
        asset = try PhotoAssetSummary(row: row)
        exactBucket = row.integer64("exactBucket")
        addedDate = row.number("ZADDEDDATE")
        inUserAlbum = row.integer("inUserAlbum") == 1
        directory = row.string("directory")
        perceptualAlbum = row.integer64("perceptual")
    }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.asset.isFavorite != rhs.asset.isFavorite { return lhs.asset.isFavorite }
        if lhs.inUserAlbum != rhs.inUserAlbum { return lhs.inUserAlbum }
        if lhs.asset.isEdited != rhs.asset.isEdited { return lhs.asset.isEdited }
        if lhs.addedDate != rhs.addedDate {
            guard let earlier = lhs.addedDate else { return false }
            return rhs.addedDate.map { earlier < $0 } ?? true
        }
        return lhs.asset.id < rhs.asset.id
    }
}

private struct DuplicateAudit {
    let candidates: [DuplicateCandidate]

    func page(for request: PhotosDuplicatesRequest, library: URL) -> PhotoPage<PhotoDuplicateGroup> {
        let exact = exactMatches()
        let verified = request.verifyHash ? hashMatches(exact, library: library) : nil
        var groups = verified?.groups ?? exact.map { PhotoDuplicateGroup(members: $0, kind: .exact) }
        if request.includePerceptual { groups += perceptualMatches(coveredBy: groups) }
        groups.sort {
            if $0.reclaimableBytes != $1.reclaimableBytes { return $0.reclaimableBytes > $1.reclaimableBytes }
            if $0.keeper.id != $1.keeper.id { return $0.keeper.id < $1.keeper.id }
            return $0.matchKind.rawValue < $1.matchKind.rawValue
        }
        return PhotoPage(
            items: (request.all ? groups : Array(groups.prefix(request.pageLimit))).map { $0.with(view: request.view) },
            total: groups.count,
            warnings: verified?.warnings ?? [],
            totalReclaimableBytes: groups.reduce(0) { $0 + $1.reclaimableBytes }
        )
    }

    private func exactMatches() -> [[DuplicateCandidate]] {
        var buckets: [Int64: [DuplicateCandidate]] = [:]
        for candidate in candidates {
            if let key = candidate.exactBucket { buckets[key, default: []].append(candidate) }
        }
        return buckets.values.flatMap { members in
            members[0].asset.mediaKind == "video" ? videoMatches(members) : [members]
        }
    }

    private func videoMatches(_ members: [DuplicateCandidate]) -> [[DuplicateCandidate]] {
        let ordered = members.compactMap { member -> (Double, DuplicateCandidate)? in
            guard let duration = member.asset.duration, duration.isFinite else { return nil }
            return (duration, member)
        }.sorted { $0.0 < $1.0 }

        // Anchor each group at its shortest duration so no two members span more than 0.1 seconds.
        var groups: [[DuplicateCandidate]] = []
        var start = 0
        while start < ordered.count {
            let boundary = ordered[start].0 + 0.1
            var end = start + 1
            while end < ordered.count, ordered[end].0 <= boundary.nextUp { end += 1 }
            if end - start > 1 { groups.append(ordered[start..<end].map(\.1)) }
            start = end
        }
        return groups
    }

    private func hashMatches(
        _ exact: [[DuplicateCandidate]], library: URL
    ) -> (groups: [PhotoDuplicateGroup], warnings: [String]) {
        let root = try? PhotosLocalOriginals.root(in: library)
        var groups: [PhotoDuplicateGroup] = []
        var unavailable: [String] = []
        for members in exact {
            var byDigest: [String: [DuplicateCandidate]] = [:]
            for member in members {
                let digest = root.flatMap {
                    PhotosLocalOriginals.digest(directory: member.directory, filename: member.asset.filename, in: $0)
                }
                if let digest {
                    byDigest[digest, default: []].append(member)
                } else {
                    unavailable.append(member.asset.id)
                }
            }
            for members in byDigest.values where members.count > 1 {
                groups.append(PhotoDuplicateGroup(members: members, kind: .sha256))
            }
        }
        let warnings = unavailable.sorted().map { "Could not verify local original for Media Asset \($0)." }
        return (groups, warnings)
    }

    private func perceptualMatches(coveredBy groups: [PhotoDuplicateGroup]) -> [PhotoDuplicateGroup] {
        var coveredIDs: Set<String> = []
        for group in groups {
            coveredIDs.insert(group.keeper.id)
            for extra in group.extras { coveredIDs.insert(extra.id) }
        }
        var albums: [Int64: [DuplicateCandidate]] = [:]
        for candidate in candidates {
            if let album = candidate.perceptualAlbum, album > 0 { albums[album, default: []].append(candidate) }
        }
        return albums.values.compactMap { members in
            let uncovered = members.filter { !coveredIDs.contains($0.asset.id) }
            guard uncovered.count > 1 else { return nil }
            return PhotoDuplicateGroup(members: uncovered, kind: .perceptual)
        }
    }
}
