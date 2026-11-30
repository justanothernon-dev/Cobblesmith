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

        func original(in root: URL) throws -> URL? {
            guard let filename, !filename.isEmpty, let directory else { return nil }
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

    static func matches(_ units: [PhotosImportUnit], library: URL) throws -> [URL: Match] {
        let sizes = Set(units.map(\.primary.size))
        let candidates = try PhotosSQLiteStore.read(library: library) { store in
            try Dictionary(uniqueKeysWithValues: sizes.map { size in
                (size, try store.rows("""
                    SELECT a.ZUUID, a.ZDIRECTORY, a.ZFILENAME, a.ZKIND, a.ZDURATION,
                           COALESCE(NULLIF(x.ZORIGINALWIDTH, 0), a.ZWIDTH) AS width,
                           COALESCE(NULLIF(x.ZORIGINALHEIGHT, 0), a.ZHEIGHT) AS height,
                           x.ZEXIFTIMESTAMPSTRING, x.ZORIGINALFILENAME
                    FROM ZADDITIONALASSETATTRIBUTES x JOIN ZASSET a ON a.Z_PK = x.ZASSET
                    WHERE x.ZORIGINALFILESIZE = ? AND a.ZTRASHEDSTATE = 0 ORDER BY a.ZUUID
                    """, [String(size)], map: Candidate.init))
            })
        }
        let root = library.appendingPathComponent("originals").standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw GrannyError(code: "invalid_resource", message: "The originals directory is a symbolic link.")
        }
        var matches: [URL: Match] = [:]
        for unit in units {
            let input = unit.primary
            var inputDigest: String?
            for candidate in candidates[input.size] ?? [] {
                if let original = try candidate.original(in: root) {
                    if inputDigest == nil { inputDigest = try PhotosExportCoordinator.digest(of: input.url).hex }
                    if try PhotosExportCoordinator.digest(of: original).hex == inputDigest {
                        matches[input.url] = Match(id: candidate.id, kind: .sha256)
                        break
                    }
                } else if matches[input.url] == nil, candidate.matches(input) {
                    matches[input.url] = Match(id: candidate.id, kind: .metadata)
                }
            }
        }
        return matches
    }
}
