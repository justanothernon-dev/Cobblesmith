import Foundation
import GrannyCore

/// Size-indexed lookup adapted from osxphotos, with streamed original verification as in PhotosImportChecker (MIT).
enum PhotosImportDeduplicator {
    struct Match {
        let id: String
        let kind: PhotoDuplicateMatchKind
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
        let isLive: Bool
        let hasRaw: Bool
        let size: Int
        let video: Bool

        init(_ row: PhotoSQLRow) throws {
            guard let id = row.string("ZUUID") else { throw PhotosSchemaResolver.unsupported("Missing asset UUID.") }
            self.id = id
            directory = row.string("ZDIRECTORY")
            filename = row.string("ZFILENAME")
            originalName = row.string("ZORIGINALFILENAME")
            width = row.integer("width")
            height = row.integer("height")
            timestamp = row.string("ZEXIFTIMESTAMPSTRING")
            duration = row.number("ZDURATION")
            isLive = row.integer("ZKINDSUBTYPE") == 2
            hasRaw = row.integer("hasRaw") == 1
            size = row.integer("ZORIGINALFILESIZE") ?? 0
            video = row.integer("ZKIND") == 1
        }

        func matches(_ input: PhotosInputHeader) -> Bool {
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

        func companionMatches(_ alternate: PhotosInputHeader?, root: URL, digests: Digests) throws -> Bool {
            guard let alternate else { return true }
            let motion = alternate.kind == .movie
            if let filename {
                let stem = (filename as NSString).deletingPathExtension
                let ext = motion ? "mov" : alternate.url.pathExtension
                for suffix in motion ? ["_3", ""] : ["_4", ""] {
                    let name = stem + suffix + "." + ext
                    guard name.caseInsensitiveCompare(filename) != .orderedSame else { continue }
                    if let file = try original(in: root, named: name) {
                        return try digests.hash(file) == digests.hash(alternate.url)
                    }
                }
            }
            return motion ? isLive : hasRaw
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
            let raw = columns.isSuperset(of: ["ZASSET", "ZDATASTORESUBTYPE", "ZCOMPACTUTI"]) ? """
                EXISTS (SELECT 1 FROM ZINTERNALRESOURCE r WHERE r.ZASSET = a.Z_PK AND r.ZDATASTORESUBTYPE = 17
                AND (r.ZCOMPACTUTI LIKE '%raw-image%'
                     OR CAST(r.ZCOMPACTUTI AS TEXT) IN (\(CompactUTITable.rawCodesSQL))))
                """ : "0"
            var candidates: [Int: [Candidate]] = [:]
            for start in stride(from: 0, to: sizes.count, by: 200) {
                let batch = sizes[start..<min(start + 200, sizes.count)]
                let params = Array(repeating: "?", count: batch.count).joined(separator: ",")
                try store.forEachRow("""
                    SELECT a.ZUUID, a.ZDIRECTORY, a.ZFILENAME, a.ZKIND, a.ZDURATION, a.ZKINDSUBTYPE,
                           COALESCE(NULLIF(x.ZORIGINALWIDTH, 0), a.ZWIDTH) AS width,
                           COALESCE(NULLIF(x.ZORIGINALHEIGHT, 0), a.ZHEIGHT) AS height,
                           x.ZEXIFTIMESTAMPSTRING, x.ZORIGINALFILENAME, x.ZORIGINALFILESIZE, \(raw) AS hasRaw
                    FROM ZADDITIONALASSETATTRIBUTES x JOIN ZASSET a ON a.Z_PK = x.ZASSET
                    WHERE x.ZORIGINALFILESIZE IN (\(params)) AND a.ZTRASHEDSTATE = 0 ORDER BY a.ZUUID
                    """, batch.map(String.init)) { row in
                        let candidate = try Candidate(row)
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
                let tier: PhotoDuplicateMatchKind
                if let original = try candidate.original(in: root) {
                    guard try digests.hash(original) == digests.hash(input.url) else { continue }
                    tier = .sha256
                } else {
                    guard matches[input.url] == nil, candidate.matches(input) else { continue }
                    tier = .metadata
                }
                guard try candidate.companionMatches(unit.alternate, root: root, digests: digests) else { continue }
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
