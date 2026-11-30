// Copyright (c) 2026 Evgeny Abramovich
// Copyright (c) 2019-2026 Rhet Turnbull
import Foundation
import GrannyCore

/// Size-indexed lookup adapted from osxphotos, with streamed original verification as in PhotosImportChecker (MIT).
enum PhotosImportDeduplicator {
    struct Match {
        let id: String
        let kind: PhotoDuplicateMatchKind
    }

    private struct Resource {
        let subtype: Int?
        let uti: String?
        let localAvailability: Int?
        let size: Int?
        let width: Int
        let height: Int

        init(_ row: PhotoSQLRow) {
            subtype = row.integer("ZDATASTORESUBTYPE")
            uti = CompactUTITable.identifier(row.string("ZCOMPACTUTI"))
            localAvailability = row.integer("ZLOCALAVAILABILITY")
            size = row.integer("ZDATALENGTH")
            width = row.integer("ZUNORIENTEDWIDTH") ?? 0
            height = row.integer("ZUNORIENTEDHEIGHT") ?? 0
        }

        var isLocalPrimary: Bool {
            localAvailability == 1 && (subtype == 1 || subtype == 3)
        }

        func matches(_ header: PhotosInputHeader, liveDuration: Double?) -> Bool {
            let dimensions = header.encodedMovieSize ?? CGSize(width: header.width, height: header.height)
            guard size == header.size, width == 0 || width == Int(dimensions.width.rounded()),
                  height == 0 || height == Int(dimensions.height.rounded()) else { return false }
            if header.kind == .raw { return uti?.contains("raw-image") == true }
            if let liveDuration {
                guard let seconds = header.duration, abs(seconds - liveDuration) <= 0.001 else { return false }
            }
            return true
        }
    }

    private struct Candidate {
        let id: String
        let directory: String?
        let filename: String?
        let originalName: String?
        let width: Int?
        let height: Int?
        let timestamp: String?
        let duration: Double?
        let liveDuration: Double?
        let resources: [Resource]
        let size: Int
        let video: Bool

        init(_ row: PhotoSQLRow, resources: [Resource]) throws {
            guard let id = row.string("ZUUID") else { throw PhotosSchemaResolver.unsupported("Missing asset UUID.") }
            self.id = id
            directory = row.string("ZDIRECTORY")
            filename = row.string("ZFILENAME")
            originalName = row.string("ZORIGINALFILENAME")
            width = row.integer("width")
            height = row.integer("height")
            timestamp = row.string("ZEXIFTIMESTAMPSTRING")
            duration = row.number("ZDURATION")
            liveDuration = row.number("liveDuration")
            self.resources = resources
            size = row.integer("ZORIGINALFILESIZE") ?? 0
            video = row.integer("ZKIND") == 1
        }

        func matches(_ input: PhotosInputHeader) -> Bool {
            guard directory != nil, filename?.isEmpty == false,
                  !resources.contains(where: \.isLocalPrimary) else { return false }
            guard width == input.width, height == input.height, video == (input.kind == .movie) else { return false }
            if video {
                guard let duration, let seconds = input.duration else { return false }
                return abs(duration - seconds) <= 0.5
            }
            if let capture = input.timestamp, !capture.isEmpty {
                return timestamp == capture
            }
            return originalName?.caseInsensitiveCompare(input.url.lastPathComponent) == .orderedSame
        }

        func match(_ unit: PhotosImportUnit, root: URL, digests: Digests) throws -> PhotoDuplicateMatchKind? {
            let primary: PhotoDuplicateMatchKind
            if let file = try original(in: root) {
                guard try digests.hash(file) == digests.hash(unit.primary.url) else { return nil }
                primary = .sha256
            } else {
                guard matches(unit.primary) else { return nil }
                primary = .metadata
            }
            guard let alternate = unit.alternate else { return primary }
            if let file = try companionFile(for: alternate, root: root) {
                return try digests.hash(file) == digests.hash(alternate.url) ? primary : nil
            }
            let companions = resources.filter { $0.subtype == (alternate.kind == .movie ? 18 : 17) }
            guard companions.count == 1, let resource = companions.first, resource.localAvailability != 1,
                  resource.localAvailability != nil || primary == .metadata,
                  resource.matches(alternate, liveDuration: liveDuration) else {
                return nil
            }
            return .metadata
        }

        private func companionFile(for alternate: PhotosInputHeader, root: URL) throws -> URL? {
            guard let filename else { return nil }
            let stem = (filename as NSString).deletingPathExtension
            let suffix = alternate.kind == .movie ? "_3.mov" : "_4." + alternate.url.pathExtension
            return try original(in: root, named: stem + suffix)
        }

        func original(in root: URL, named name: String? = nil) throws -> URL? {
            guard let filename = name ?? filename, !filename.isEmpty, let directory else { return nil }
            let path = root.appendingPathComponent(directory).appendingPathComponent(filename)
            let url = path.standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(root.path + "/") else {
                throw GrannyError(code: "invalid_resource", message: "Original points outside the library.",
                                  exitCode: .permissionOrGuardBlocked)
            }
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw GrannyError(code: "invalid_resource", message: "Original is not a regular file.")
                }
                return url
            } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
                return nil
            }
        }
    }

    final class Digests {
        private var cache: [URL: String] = [:]

        func hash(_ url: URL) throws -> String {
            if let existing = cache[url] { return existing }
            let digest = try PhotosExportCoordinator.digest(of: url).hex
            cache[url] = digest
            return digest
        }
    }

    private static func candidates(for sizes: [Int], library: URL) throws -> [Int: [Candidate]] {
        try PhotosSQLiteStore.read(library: library) { store in
            let columns = try store.columns(in: "ZINTERNALRESOURCE")
            let projection = ["ZASSET", "ZDATASTORESUBTYPE", "ZCOMPACTUTI", "ZLOCALAVAILABILITY",
                              "ZDATALENGTH", "ZUNORIENTEDWIDTH", "ZUNORIENTEDHEIGHT"].filter(columns.contains)
                .joined(separator: ", ")
            let hasLiveDuration = try store.columns(in: "ZASSET").contains("ZVIDEOCPDURATIONVALUE") &&
                store.columns(in: "ZADDITIONALASSETATTRIBUTES").contains("ZVIDEOCPDURATIONTIMESCALE")
            let liveDuration = hasLiveDuration ? """
                CAST(NULLIF(a.ZVIDEOCPDURATIONVALUE, 0) AS REAL) / NULLIF(x.ZVIDEOCPDURATIONTIMESCALE, 0)
                """ : "NULL"
            var candidates: [Int: [Candidate]] = [:]
            for start in stride(from: 0, to: sizes.count, by: 200) {
                let batch = sizes[start..<min(start + 200, sizes.count)]
                let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
                let bindings = batch.map(String.init)
                let selection = """
                    FROM ZADDITIONALASSETATTRIBUTES x JOIN ZASSET a ON a.Z_PK = x.ZASSET
                    WHERE x.ZORIGINALFILESIZE IN (\(params)) AND a.ZTRASHEDSTATE = 0
                    """
                var resources: [Int: [Resource]] = [:]
                if columns.isSuperset(of: ["ZASSET", "ZDATASTORESUBTYPE"]) {
                    try store.forEachRow("""
                        SELECT \(projection) FROM ZINTERNALRESOURCE WHERE ZASSET IN (SELECT a.Z_PK \(selection))
                        AND ZDATASTORESUBTYPE IN (1, 3, 17, 18)
                        """, bindings) { row in
                            if let key = row.integer("ZASSET") { resources[key, default: []].append(Resource(row)) }
                        }
                }
                try store.forEachRow("""
                    SELECT a.Z_PK, a.ZUUID, a.ZDIRECTORY, a.ZFILENAME, a.ZKIND, a.ZDURATION,
                           COALESCE(NULLIF(x.ZORIGINALWIDTH, 0), a.ZWIDTH) AS width,
                           COALESCE(NULLIF(x.ZORIGINALHEIGHT, 0), a.ZHEIGHT) AS height,
                           x.ZEXIFTIMESTAMPSTRING, x.ZORIGINALFILENAME, x.ZORIGINALFILESIZE,
                           \(liveDuration) AS liveDuration
                    \(selection) ORDER BY a.ZUUID
                    """, bindings) { row in
                        let assetResources = row.integer("Z_PK").flatMap { resources[$0] } ?? []
                        let candidate = try Candidate(row, resources: assetResources)
                        candidates[candidate.size, default: []].append(candidate)
                    }
            }
            return candidates
        }
    }

    static func matches(
        _ units: [PhotosImportUnit], library: URL, digests: Digests = Digests()
    ) throws -> [URL: Match] {
        let candidates = try candidates(for: Array(Set(units.map(\.primary.size))), library: library)
        let root = library.appendingPathComponent("originals").standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw GrannyError(code: "invalid_resource", message: "The originals directory is a symbolic link.")
        }
        var matches: [URL: Match] = [:]
        for unit in units {
            let input = unit.primary
            for candidate in candidates[input.size] ?? [] {
                guard let tier = try candidate.match(unit, root: root, digests: digests),
                      tier == .sha256 || matches[input.url] == nil else { continue }
                matches[input.url] = Match(id: candidate.id, kind: tier)
                if tier == .sha256 { break }
            }
        }
        return matches
    }

    /// Only hash incoming units that share a primary byte count. Compare every resource in role order.
    static func batchDuplicates(_ units: [PhotosImportUnit], digests: Digests) throws -> [URL: URL] {
        var duplicates: [URL: URL] = [:]
        for group in Dictionary(grouping: units, by: \.primary.size).values where group.count > 1 {
            var first: [[String]: URL] = [:]
            for unit in group {
                let key = try unit.input.resources.map { try $0.role + ":" + digests.hash($0.fileURL) }
                if let existing = first[key] {
                    duplicates[unit.primary.url] = existing
                } else {
                    first[key] = unit.primary.url
                }
            }
        }
        return duplicates
    }
}
