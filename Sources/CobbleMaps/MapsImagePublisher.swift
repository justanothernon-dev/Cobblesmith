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
        try checkDestination(destination, overwrite: options.overwrite)
        let image = try await render()
        let data = try encode(image.cgImage, format: options.format)
        try SmithPublishedFile.writeData(data, to: destination, overwrite: options.overwrite)
        return MapImageReceipt(
            path: destination.path, format: options.format, widthPx: image.widthPx,
            heightPx: image.heightPx, bytes: data.count, center: image.coordinate,
            spanMeters: span, style: style)
    }

    private func checkDestination(_ destination: URL, overwrite: Bool) throws {
        let descriptor = try SmithPathSafety.openOutputDirectory(destination.deletingLastPathComponent())
        defer { close(descriptor) }
        let policy = SmithPublishErrorPolicy.standard
        var info = stat()
        if fstatat(descriptor, destination.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw policy.protectedTarget("Expected a regular file.")
            }
            guard overwrite else { throw policy.destinationExists(destination) }
        } else if errno != ENOENT {
            throw policy.publishFailed("Could not inspect image destination.")
        }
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
