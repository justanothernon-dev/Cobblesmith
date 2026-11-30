import AVFoundation
import Foundation
import GrannyCore
import ImageIO
import UniformTypeIdentifiers

struct PhotosInputHeader {
    enum Kind { case still, compressed, raw, movie }
    let url: URL
    let kind: Kind
    let size: Int
    let width: Int
    let height: Int
    var timestamp: String?
    var camera: String?
    var identifier: String?
    var duration: Double?
    var encodedMovieSize: CGSize?

    private static let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "nrw", "arw", "raf", "orf", "rw2",
                                                     "pef", "srw", "raw"]

    static func supports(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        return rawExtensions.contains(ext) || type?.conforms(to: .image) == true || type?.conforms(to: .movie) == true
    }

    static func read(_ url: URL) async throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard let size = values.fileSize, values.isRegularFile == true else { throw invalid(url) }
        let ext = url.pathExtension.lowercased()
        if UTType(filenameExtension: ext)?.conforms(to: .movie) == true {
            return try await movie(url, size: size)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String) else {
            throw invalid(url)
        }
        let kind: Kind
        if type.conforms(to: .rawImage) || (type == .tiff && ext == "dng") {
            kind = .raw
        } else if type.conforms(to: .jpeg) || type.conforms(to: .heic) || type.conforms(to: .heif) {
            kind = .compressed
        } else {
            kind = .still
        }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        return Self(url: url, kind: kind, size: size, width: width, height: height,
                    timestamp: exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
                    camera: tiff?[kCGImagePropertyTIFFModel] as? String, identifier: maker?["17"] as? String)
    }

    private static func movie(_ url: URL, size: Int) async throws -> Self {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw invalid(url) }
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let dimensions = naturalSize.applying(transform)
        let items = try await asset.loadMetadata(for: .quickTimeMetadata)
        let id = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .quickTimeMetadataContentIdentifier)
        return try await Self(url: url, kind: .movie, size: size, width: Int(abs(dimensions.width).rounded()),
                              height: Int(abs(dimensions.height).rounded()), identifier: id.first?.load(.stringValue),
                              duration: asset.load(.duration).seconds, encodedMovieSize: naturalSize)
    }

    static func invalid(_ url: URL) -> GrannyError {
        GrannyError(code: "invalid_resource", message: "Cannot import media from \(url.lastPathComponent).",
                    exitCode: .usageError)
    }
}

struct PhotosImportUnit {
    let primary: PhotosInputHeader
    var alternate: PhotosInputHeader?

    var input: PhotoCreationUnitInput {
        var kind = "single"
        var resources = [resource(primary, role: primary.kind == .movie ? "video" : "photo")]
        if let alternate {
            let live = alternate.kind == .movie
            kind = live ? "live_pair" : "raw_pair"
            resources.append(resource(alternate, role: live ? "paired_video" : "raw_alternate"))
        }
        return PhotoCreationUnitInput(unitKind: kind, resources: resources)
    }

    private func resource(_ header: PhotosInputHeader, role: String) -> PhotoCreationResourceInput {
        PhotoCreationResourceInput(role: role, fileURL: header.url, originalFilename: header.url.lastPathComponent)
    }
}

enum PhotosInputPairGrouper {
    static func units(paths: [String], noPair: Bool) async throws -> [PhotosImportUnit] {
        var files: [PhotosInputHeader] = []
        var seen: Set<URL> = []
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            let urls = isDirectory ? try contents(of: url) : [url]
            for file in urls where seen.insert(file.resolvingSymlinksInPath()).inserted {
                guard PhotosInputHeader.supports(file) else { throw PhotosInputHeader.invalid(file) }
                files.append(try await PhotosInputHeader.read(file))
            }
        }
        guard !files.isEmpty else { throw PhotosErrorTranslator.usage("Supply at least one supported media file.") }
        return noPair ? files.map { PhotosImportUnit(primary: $0) } : pair(files)
    }

    private static func contents(of directory: URL) throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        let entries = try FileManager.default.contentsOfDirectory(at: directory,
                                                                  includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles])
        var files: [URL] = []
        for url in entries {
            let values = try url.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true, values.isPackage != true {
                files += try contents(of: url)
            } else if values.isRegularFile == true, PhotosInputHeader.supports(url) {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    private struct RawKey: Hashable {
        let stem: String
        let timestamp: String
        let camera: String?
        let width: Int?
        let height: Int?
    }

    private static func pair(_ files: [PhotosInputHeader]) -> [PhotosImportUnit] {
        var pairs: [URL: PhotosImportUnit] = [:]
        var consumed: Set<URL> = []
        func match(_ group: [PhotosInputHeader], alternate: PhotosInputHeader.Kind) {
            guard group.count == 2, let other = group.first(where: { $0.kind == alternate }),
                  let primary = group.first(where: { $0.kind != alternate }) else { return }
            pairs[group[0].url] = PhotosImportUnit(primary: primary, alternate: other)
            consumed.formUnion(group.map(\.url))
        }
        let liveCandidates = files.filter {
            $0.identifier?.isEmpty == false && ($0.kind != .movie || $0.url.pathExtension.lowercased() == "mov")
        }
        let byIdentifier = Dictionary(grouping: liveCandidates) { header in
            let id = header.identifier ?? ""
            // ImageIO encodes short identifiers in the 36-byte MakerApple field with trailing periods.
            return id.utf8.count < 36 ? id + String(repeating: ".", count: 36 - id.utf8.count) : id
        }
        for group in byIdentifier.values {
            match(group, alternate: .movie)
        }
        let rawCandidates = files.filter {
            !consumed.contains($0.url) && $0.timestamp?.isEmpty == false && ($0.kind == .raw || $0.kind == .compressed)
        }
        let groups = Dictionary(grouping: rawCandidates) {
            RawKey(stem: $0.url.deletingPathExtension().lastPathComponent.lowercased(),
                   timestamp: $0.timestamp ?? "", camera: $0.camera,
                   width: $0.camera == nil ? $0.width : nil, height: $0.camera == nil ? $0.height : nil)
        }
        for group in groups.values { match(group, alternate: .raw) }
        return files.compactMap { file in
            if let unit = pairs[file.url] { return unit }
            return consumed.contains(file.url) ? nil : PhotosImportUnit(primary: file)
        }
    }
}
