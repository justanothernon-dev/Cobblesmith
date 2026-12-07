import Darwin
import Foundation
import ImageIO
import SmithCore
import UniformTypeIdentifiers

struct MapsImagePublisher: Sendable {
    let home: URL

    func publish(
        options: MapImageOptions, span: Double? = nil, style: MapSnapshotStyle? = nil,
        render: () async throws -> RenderedMapImage
    ) async throws -> MapImageReceipt {
        let pathContext = SmithPathValidationContext(homeDirectories: [home] + SmithPathSafety.liveHomes())
        let destination = try SmithPathSafety.validatedOutputFile(options.out, context: pathContext)
        let parent = destination.deletingLastPathComponent()
        let descriptor = try SmithPathSafety.openOutputDirectory(parent)
        defer { close(descriptor) }
        let policy = SmithPublishErrorPolicy.standard
        var info = stat()
        if fstatat(descriptor, destination.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw policy.protectedTarget("Expected a regular file.")
            }
            guard options.overwrite else { throw policy.destinationExists(destination) }
        } else if errno != ENOENT {
            throw policy.publishFailed("Could not inspect image destination.")
        }
        let image = try await render()
        let data = try encode(image.cgImage, format: options.format)
        let temp = parent.appendingPathComponent(".cobble-maps-\(UUID()).tmp")
        let file = openat(descriptor, temp.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw policy.publishFailed("Could not create the staged image.") }
        defer { _ = unlinkat(descriptor, temp.lastPathComponent, 0) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw policy.publishFailed("Could not write the staged image: \(error.localizedDescription)")
        }
        let context = SmithPublishPinnedContext(
            directory: parent, outputFD: descriptor, scratch: parent,
            overwrite: options.overwrite)
        try SmithPublishedFile.publishAll([.init(temp: temp, destination: destination)], context: context)
        return MapImageReceipt(
            path: destination.path, format: options.format, widthPx: image.widthPx,
            heightPx: image.heightPx, bytes: data.count, center: image.coordinate,
            spanMeters: span, style: style)
    }

    private func encode(_ image: CGImage, format: MapImageFormat) throws -> Data {
        let buffer = NSMutableData()
        let type = format == .jpeg ? UTType.jpeg : UTType.png
        guard let writer = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil) else {
            throw MapKitErrorTranslator.renderFailed
        }
        let options = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary : nil
        CGImageDestinationAddImage(writer, image, options)
        guard CGImageDestinationFinalize(writer) else { throw MapKitErrorTranslator.renderFailed }
        return buffer as Data
    }
}
