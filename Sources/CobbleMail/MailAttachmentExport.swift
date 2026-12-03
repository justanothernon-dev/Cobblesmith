import Darwin
import Foundation
import SmithCore

enum MailAttachmentExport {
    private static let unsafe = SmithError(code: "unsafe_attachment_destination",
                                           message: "Choose a direct path outside protected Apple containers.",
                                           exitCode: .usageError)
    private static let failed = SmithError(code: "attachment_export_failed",
                                           message: "The attachment could not be saved. Check the output directory.")

    static func write(_ data: Data, to path: String) throws -> String {
        let original = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), !path.hasSuffix("/"), original.allSatisfy(MailFilePath.safeComponent),
              let filename = original.last else { throw unsafe }
        let components = Self.systemPath(original)
        try checkProtected(components)
        let written = try MailFilePath.withDirectory(root: "/", components: Array(components.dropLast()),
                                                     unsafe: unsafe, unavailable: failed) { directory in
            try write(data, filename: filename, directory: directory)
            return true
        }
        guard written == true else { throw failed }
        return path
    }

    private static func systemPath(_ components: [String]) -> [String] {
        let dataVolume = ["system", "volumes", "data"]
        if components.prefix(3).map({ $0.lowercased() }) == dataVolume {
            return Array(components.dropFirst(3))
        }
        // macOS supplies these root-level aliases, including its temporary directory.
        if let first = components.first?.lowercased(), ["tmp", "var", "etc"].contains(first) {
            return ["private", first] + components.dropFirst()
        }
        return components
    }

    private static func checkProtected(_ components: [String]) throws {
        let destination = components.map { $0.lowercased() }
        let homes = [SmithPaths.homeDirectoryURL(), FileManager.default.homeDirectoryForCurrentUser]
        let protectedPaths: [[String]] = [
            [".config", "cobble"],
            [".local", "state", "cobble"],
            [".local", "opt", "cobble"],
            ["Library", "Mail"],
            ["Library", "Messages"],
            ["Library", "Containers"],
            ["Library", "Group Containers"],
            ["Library", "Calendars"],
            ["Library", "Reminders"],
            ["Library", "Keychains"],
            ["Library", "Cookies"],
            ["Library", "Preferences"],
            ["Library", "Application Support", "Cobblesmith"],
            ["Library", "Application Support", "AddressBook"],
            ["Library", "Application Support", "com.apple.TCC"],
            ["Pictures", "Photos Library.photoslibrary"]
        ]
        for home in homes {
            for root in [home, home.resolvingSymlinksInPath()] {
                let base = systemPath(root.path.split(separator: "/").map(String.init))
                for relative in protectedPaths {
                    let prefix = (base + relative).map { $0.lowercased() }
                    if destination.starts(with: prefix) { throw unsafe }
                }
            }
        }
    }

    private static func validate(_ filename: String, directory: Int32) throws {
        var info = stat()
        if fstatat(directory, filename, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw unsafe }
        } else if errno != ENOENT {
            throw failed
        }
    }

    private static func write(_ data: Data, filename: String, directory: Int32) throws {
        try validate(filename, directory: directory)
        let temporary = ".cobble-attachment-" + UUID().uuidString
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failed }
        defer { _ = unlinkat(directory, temporary, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw failed
        }
        try validate(filename, directory: directory)
        guard renameat(directory, temporary, directory, filename) == 0 else { throw failed }
    }
}

extension MailLocalFiles {
    func export(
        _ request: MailAttachmentRequest, email: MailEmailItem, indexed: [MailIndexedAttachment]
    ) throws -> MailAttachmentReceipt {
        let locations = try buckets(for: email)
        let matches = indexed.filter { (request.part == nil || request.part == $0.part)
            && (request.name == nil || request.name == $0.name) }
        // Export an unambiguously indexed cached attachment directly even if the enclosing .emlx exceeds 32 MiB.
        if matches.count == 1, let direct = matches.first,
           let cachedBytes = try cached(direct, rowID: email.rowID, at: locations) {
            let path = try MailAttachmentExport.write(cachedBytes, to: request.output)
            return MailAttachmentReceipt(account: email.account, emailId: email.emailId, name: direct.name,
                                         part: direct.part, path: path, bytesWritten: cachedBytes.count)
        }
        let message = try message(email, at: locations)
        let inline = message?.content.attachments ?? []
        let attachment = try Self.select(request, indexed: matches, inline: inline)
        let bytes = try attachment.bytes ?? attachment.name.flatMap {
            try cached(MailIndexedAttachment(part: attachment.part, name: $0),
                       rowID: email.rowID, at: message.map { [$0.bucket] } ?? locations)
        }
        guard let bytes else { throw MailLocalError.attachmentMissing }
        let path = try MailAttachmentExport.write(bytes, to: request.output)
        return MailAttachmentReceipt(account: email.account, emailId: email.emailId, name: attachment.name,
                                     part: attachment.part, path: path, bytesWritten: bytes.count)
    }

    private static func select(
        _ request: MailAttachmentRequest, indexed: [MailIndexedAttachment], inline: [MailInlineAttachment]
    ) throws -> MailInlineAttachment {
        if let first = indexed.first {
            try requireUnambiguous(indexed.count, request: request)
            let exact = inline.first { $0.part == first.part && ($0.name == nil || $0.name == first.name) }
            return MailInlineAttachment(part: first.part, name: first.name, bytes: exact?.bytes)
        }
        let matching = inline.filter { (request.part == nil || request.part == $0.part)
            && (request.name == nil || request.name == $0.name) }
        try requireUnambiguous(matching.count, request: request)
        guard let first = matching.first else { throw MailLocalError.attachmentMissing }
        return first
    }

    private static func requireUnambiguous(_ count: Int, request: MailAttachmentRequest) throws {
        if count > 1, request.name != nil || request.part != nil {
            throw SmithError(code: "ambiguous_attachment",
                             message: "Multiple attachments match. Pass both --name and --part.",
                             exitCode: .usageError)
        }
    }
}
