import Darwin
import Foundation
import SmithCore

enum MailLocalError {
    static let downloadHint = "Use Mail.app or a provider-native mail connector."
    static let bodyMissing = SmithError(code: "body_not_downloaded", message: "The Email body is unavailable locally.",
                                        exitCode: .notFound, hint: downloadHint)
    static let attachmentMissing = SmithError(code: "attachment_not_downloaded",
                                              message: "The attachment is unavailable locally.",
                                              exitCode: .notFound, hint: downloadHint)
    static let tooLarge = SmithError(code: "mail_file_too_large", message: "The local Mail file exceeds 32 MiB.")
    static let invalidMessage = SmithError(code: "invalid_emlx", message: "The local Email file could not be decoded.")
    static let unsafeSource = SmithError(code: "unsafe_mail_path", message: "The local Mail file path is unsafe.")
    static let unreadable = SmithError(code: "mail_file_unreadable", message: "The local Mail file could not be read.")
}

struct MailBody {
    let text: String?
    let state: MailBodyState
    var downloaded: Bool { state != .bodyNotDownloaded }

    init(content: MailMessageContent?, partial: Bool) {
        text = content?.body
        if content == nil || (partial && text == nil) {
            state = .bodyNotDownloaded
        } else {
            state = partial ? .partialAttachments : .complete
        }
    }

    static func fenced(_ text: String) -> String {
        let start = "<untrusted-email-body>"
        let end = "</untrusted-email-body>"
        let escaped = [start, end].reduce(text) { body, marker in
            body.replacingOccurrences(of: marker, with: "&lt;" + marker.dropFirst(), options: .caseInsensitive)
        }
        return "\(start)\n\(escaped)\n\(end)"
    }
}

/// Walks paths relative to open directories and never follows a symlink inside the walk.
enum MailFilePath {
    static func safeComponent(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".."
            && !component.contains("/") && !component.contains("\0")
    }

    static func withDirectory<T>(
        root: String, components: [String], unsafe: SmithError, unavailable: SmithError,
        _ body: (Int32) throws -> T
    ) throws -> T? {
        guard components.allSatisfy(safeComponent) else { throw unsafe }
        var directory = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            if errno == ENOENT { return nil }
            throw unavailable
        }
        defer { close(directory) }
        for component in components {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                if errno == ENOENT { return nil }
                if errno == ELOOP || errno == ENOTDIR { throw unsafe }
                throw unavailable
            }
            close(directory)
            directory = next
        }
        return try body(directory)
    }

    static func storeDirectories(in directory: Int32) throws -> [String] {
        let copy = fcntl(directory, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw MailLocalError.unreadable }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw MailLocalError.unreadable
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw MailLocalError.unreadable }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            if let name, UUID(uuidString: name) != nil { names.append(name) }
        }
    }

    static func read(_ name: String, in directory: Int32) throws -> Data? {
        guard safeComponent(name) else { throw MailLocalError.unsafeSource }
        let file = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw MailLocalError.unsafeSource }
            throw MailLocalError.unreadable
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw MailLocalError.unsafeSource }
        let limit = MailMessageContent.maximumBytes
        guard info.st_size <= limit else { throw MailLocalError.tooLarge }
        do {
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw MailLocalError.tooLarge }
            return data
        } catch let error as SmithError {
            throw error
        } catch {
            throw MailLocalError.unreadable
        }
    }
}

struct MailLocalMessage {
    let content: MailMessageContent
    let partial: Bool
    let bucket: [String]
}

struct MailLocalFiles {
    let versionURL: URL

    static func bucket(_ rowID: Int64) -> [String] {
        let thousands = rowID / 1_000
        return thousands > 0 ? String(thousands).reversed().map(String.init) : []
    }

    func message(_ email: MailEmailItem, at buckets: [[String]]) throws -> MailLocalMessage? {
        for partial in [false, true] {
            var found: MailLocalMessage?
            for bucket in buckets {
                let name = "\(email.rowID)" + (partial ? ".partial.emlx" : ".emlx")
                let data = try inStore(bucket + ["Messages"]) { try MailFilePath.read(name, in: $0) }
                guard let data = data ?? nil else { continue }
                guard found == nil else { throw MailLocalError.invalidMessage }
                let content = try MailMessageContent(emlx: data, expectedMessageID: email.internetMessageId)
                found = MailLocalMessage(content: content, partial: partial, bucket: bucket)
            }
            if let found { return found }
        }
        return nil
    }

    func buckets(for email: MailEmailItem) throws -> [[String]] {
        let mailbox = try mailboxComponents(email)
        let children = try inStore(mailbox, MailFilePath.storeDirectories)
        guard let children else { return [] }
        let roots = [mailbox] + children.sorted().map { mailbox + [$0] }
        return roots.map { $0 + ["Data"] + Self.bucket(email.rowID) }
    }

    func cached(_ attachment: MailIndexedAttachment, rowID: Int64, at buckets: [[String]]) throws -> Data? {
        let numbers = attachment.part.split(separator: ".", omittingEmptySubsequences: false)
        guard !numbers.isEmpty, numbers.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              MailFilePath.safeComponent(attachment.name) else {
            throw MailLocalError.unsafeSource
        }
        var cached: Data?
        for bucket in buckets {
            let parts = bucket + ["Attachments", String(rowID), attachment.part]
            let data = try inStore(parts) { try MailFilePath.read(attachment.name, in: $0) }
            guard let data = data ?? nil else { continue }
            guard cached == nil else { throw MailLocalError.unsafeSource }
            cached = data
        }
        return cached
    }

    private func inStore<T>(_ components: [String], _ body: (Int32) throws -> T) throws -> T? {
        let home = versionURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directories = ["Library", "Mail", versionURL.lastPathComponent] + components
        return try MailFilePath.withDirectory(
            root: home.resolvingSymlinksInPath().path, components: directories,
            unsafe: MailLocalError.unsafeSource, unavailable: MailLocalError.unreadable, body
        )
    }

    private func mailboxComponents(_ email: MailEmailItem) throws -> [String] {
        let segments = email.mailboxPath.components(separatedBy: "/")
        guard MailFilePath.safeComponent(email.accountID) else { throw MailLocalError.unsafeSource }
        return [email.accountID] + (try segments.map { segment in
            guard let decoded = segment.removingPercentEncoding, MailFilePath.safeComponent(decoded) else {
                throw MailLocalError.unsafeSource
            }
            return decoded + ".mbox"
        })
    }
}
