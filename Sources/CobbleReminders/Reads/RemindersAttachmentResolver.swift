import CryptoKit
import Foundation
import UniformTypeIdentifiers

// Content-addressed attachment lookup adapted from remctl (MIT).
// Copyright (c) 2026 RemCTL contributors.
struct RemindersAttachmentResolver {
    private let directories: [URL]
    private static let maximumBytes = 16 * 1_024 * 1_024

    init(storesDirectory: URL) {
        let root = storesDirectory.deletingLastPathComponent().appendingPathComponent("Files")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let resolvedRoot = root.resolvingSymlinksInPath().path + "/"
        directories = names.sorted().filter { $0.hasPrefix("Account-") }.map {
            root.appendingPathComponent($0).appendingPathComponent("Attachments")
        }.filter { $0.resolvingSymlinksInPath().path.hasPrefix(resolvedRoot) }
    }

    private func verifiedPath(_ attachment: ReminderAttachmentRecord) -> String? {
        guard let digest = attachment.sha512?.lowercased(), digest.count == 128,
              digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let suffix = (attachment.filename as NSString?)?.pathExtension.lowercased()
        let preferred = attachment.uti.flatMap { UTType($0)?.preferredFilenameExtension }
        let extensions = [suffix, preferred].compactMap { $0 }.filter {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        for directory in directories {
            let preferred = extensions.map { directory.appendingPathComponent("\(digest).\($0)") }
            if let match = preferred.first(where: { Self.matches($0, digest: digest) }) { return match.path }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let candidates = names.filter { $0.lowercased().hasPrefix("\(digest).") }.sorted().map {
                directory.appendingPathComponent($0)
            }
            if let match = candidates.first(where: { !preferred.contains($0) && Self.matches($0, digest: digest) }) {
                return match.path
            }
        }
        return nil
    }

    private static func matches(_ url: URL, digest: String) -> Bool {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= maximumBytes,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do {
            let data = try file.read(upToCount: maximumBytes + 1) ?? Data()
            guard data.count == size else { return false }
            return SHA512.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest
        } catch {
            return false
        }
    }

    func verify(_ attachment: ReminderAttachmentRecord) -> ReminderAttachmentRecord {
        let path = verifiedPath(attachment)
        return .init(
            kind: attachment.kind, filename: attachment.filename, uti: attachment.uti, byteSize: attachment.byteSize,
            width: attachment.width, height: attachment.height, sha512: attachment.sha512,
            path: path, verified: path != nil
        )
    }
}
