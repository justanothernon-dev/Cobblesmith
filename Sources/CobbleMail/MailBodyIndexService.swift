import Foundation
import SmithCore

public enum MailBodyIndexOperation: String, Sendable {
    case status, sync, rebuild
}

/// Keeps the body index in step with the Mail Accounts the caller may read. A sync never opens an Email
/// outside those accounts, so each account carries its own watermark.
public struct MailBodyIndexService {
    private static let fetchLimit = 20_000
    private static let batchSize = 200

    let config: SmithConfig
    let rule: ScopeDomainRule?
    var bodyIndex = MailBodyIndex.live()
    var locate: () throws -> MailIndex = MailIndex.locate

    public init(config: SmithConfig, rule: ScopeDomainRule?) {
        self.config = config
        self.rule = rule
    }

    public func run(
        _ operation: MailBodyIndexOperation
    ) throws -> (meta: MailResponseMeta, status: MailBodyIndexStatus) {
        let command = "mail index " + operation.rawValue
        if operation == .status {
            let scopedIDs: [String]?
            if let rule {
                let accounts = try MailAccounts(config: config, rule: rule, requested: [], all: true, listing: true)
                scopedIDs = Array(accounts.mapping.values)
            } else {
                scopedIDs = nil
            }
            return (MailResponseMeta(command: command, indexFreshness: nil), bodyIndex.status(accountIDs: scopedIDs))
        }
        let (accounts, index) = try MailAccounts.resolve(
            config: config, rule: rule, selection: .init(requested: [], all: true, listing: true), locate: locate
        )
        let storeIdentity = try index.storeIdentity()
        let ownerReset = operation == .rebuild && rule == nil
        let scopedAccountIDs = rule == nil ? nil : Array(accounts.mapping.values)
        try bodyIndex.update(
            storeVersion: index.version, storeIdentity: storeIdentity, resetAll: ownerReset
        ) { writer in
            if operation == .rebuild, rule != nil {
                try writer.clearAccounts(Array(accounts.mapping.values))
            }
            try sync(accounts, from: index, into: writer)
        }
        let meta = MailResponseMeta(command: command, indexFreshness: index.freshness(newest: nil))
        return (meta, bodyIndex.status(accountIDs: scopedAccountIDs))
    }

    private func sync(_ accounts: MailAccounts, from index: MailIndex, into writer: MailBodyIndexWriter) throws {
        let accountIDs = Array(accounts.mapping.values)
        let files = MailLocalFiles(versionURL: index.url.deletingLastPathComponent().deletingLastPathComponent())
        func write(_ emails: [MailEmailItem], advancing: Bool, gone: [Int64] = []) throws {
            for start in stride(from: 0, to: emails.count, by: Self.batchSize) {
                let slice = emails[start..<min(start + Self.batchSize, emails.count)]
                try writer.write(Self.batch(slice, files: files, tokens: writer.tokens, advancing: advancing))
            }
            if !gone.isEmpty { try writer.write(MailBodyIndexBatch(gone: gone)) }
        }

        // Emails whose body was missing on an earlier pass: index those Mail has downloaded since.
        let pending = try writer.pending(accountIDs)
        if !pending.isEmpty {
            let emails = try index.read {
                try MailQueries(database: $0, accounts: accounts).bodyIndexEmails(rowIDs: pending)
            }
            let found = Set(emails.map(\.rowID))
            try write(emails, advancing: false, gone: pending.filter { !found.contains($0) })
        }

        while true {
            let watermarks = try writer.watermarks(accountIDs)
            // A short snapshot per pass, so a long sync never holds back Mail's own checkpoints.
            let emails = try index.read {
                try MailQueries(database: $0, accounts: accounts)
                    .bodyIndexEmails(after: watermarks, limit: Self.fetchLimit)
            }
            try write(emails, advancing: true)
            if emails.count < Self.fetchLimit {
                try writer.markCovered(accountIDs)
                return
            }
        }
    }

    private static func batch(
        _ emails: ArraySlice<MailEmailItem>, files: MailLocalFiles, tokens: MailBodyTokens, advancing: Bool
    ) -> MailBodyIndexBatch {
        var batch = MailBodyIndexBatch()
        for email in emails {
            if advancing { batch.watermarks[MailBodyIndex.accountKey(email.accountID)] = email.rowID }
            // An unreadable or undecodable file is retried like a body Mail has not downloaded yet.
            let message = try? files.message(email, at: files.buckets(for: email))
            let body = MailBody(content: message?.content, partial: message?.partial == true)
            guard let message, body.downloaded else {
                batch.missing[email.rowID] = email.accountID
                continue
            }
            let text = [message.content.subject, body.text].compactMap { $0 }.joined(separator: "\n")
            batch.documents.append(tokens.document(rowID: email.rowID, accountID: email.accountID, text: text))
        }
        return batch
    }
}
