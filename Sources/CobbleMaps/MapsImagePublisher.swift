import Darwin
import Foundation
import ImageIO
import SmithCore
import UniformTypeIdentifiers

struct MapsImagePublisher: Sendable {
    let home: URL

    func publish(out: String, overwrite: Bool, render: () async throws -> RenderedMapImage) async throws
        -> MapImageReceipt {
        let destination = try validatedDestination(out)
        try checkDestination(destination, overwrite: overwrite)
        let image = try await render()
        let data = try encode(image.cgImage)
        try SmithPublishedFile.writeData(data, to: destination, overwrite: overwrite)
        return MapImageReceipt(path: destination.path, bytes: data.count, center: image.coordinate)
    }

    func validatedDestination(_ path: String) throws -> URL {
        let context = SmithPathValidationContext(homeDirectories: [home] + SmithPathSafety.liveHomes())
        return try SmithPathSafety.validatedOutputFile(path, context: context)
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

    private func encode(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        let type = UTType.jpeg.identifier as CFString
        guard let writer = CGImageDestinationCreateWithData(buffer, type, 1, nil) else {
            throw MapKitErrorTranslator.renderFailed
        }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(writer, image, options)
        guard CGImageDestinationFinalize(writer) else { throw MapKitErrorTranslator.renderFailed }
        return buffer as Data
    }
}
