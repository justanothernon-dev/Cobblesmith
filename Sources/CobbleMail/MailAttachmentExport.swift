import Foundation
import SmithCore

enum MailAttachmentExport {
    private static let unsafe = SmithError(code: "unsafe_attachment_destination",
                                           message: "Choose a direct path outside protected Apple containers.",
                                           exitCode: .usageError)
    private static let failed = SmithError(code: "attachment_export_failed",
                                           message: "The attachment could not be saved. Check the output directory.")

    private static let paths = SmithPathSafetyErrorPolicy(invalidPath: { _ in unsafe }, protectedPath: { _ in unsafe })
    private static let publication = SmithPublishErrorPolicy(
        destinationExists: { _ in failed }, protectedTarget: { _ in unsafe },
        publishFailed: { _ in failed }, rollbackFailed: { _ in failed }
    )

    static func write(_ data: Data, to path: String) throws -> String {
        let url = try SmithPathSafety.validatedOutputFile(path, requireAbsolute: true, context: .init(policy: paths))
        try SmithPublishedFile.writeBatch(
            [(url, data)], overwrite: true, createIntermediate: false, policy: publication
        )
        return path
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
