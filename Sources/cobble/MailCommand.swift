import ArgumentParser
import CobbleMail
import Foundation
import SmithCore

struct MailCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mail", abstract: "Read local Apple Mail.",
        subcommands: [MailAccountsCommand.self, MailboxesCommand.self, MailSearchCommand.self,
                      MailThreadsCommand.self, MailDraftsCommand.self, MailGetCommand.self,
                      MailReadBodiesCommand.self, MailThreadCommand.self, MailAttachmentsCommand.self,
                      MailIndexCommand.self])
}

struct MailSelection: ParsableArguments {
    @Option(help: "Mail Account alias.") var account: String?
    @Flag(help: "Include all permitted Mail Accounts.") var allAccounts = false
}

extension CommandRoute {
    /// A Mail read, served only inside the Permission Host. `resolving` lets a command settle its operation
    /// against the caller's working directory once it runs there.
    static func mailRead(
        _ command: some CobbleCommand, _ selection: MailSelection, _ operation: MailOperation,
        resolving: ((WarmHostInvocation) throws -> MailOperation)? = nil
    ) -> CommandRoute {
        var route = CommandRoute.host { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
            let reader = MailReader(config: host.context.config, rule: host.context.scopeRule,
                                    resolver: host.contactResolver)
            let result = try reader.read(try resolving?(host) ?? operation, account: selection.account,
                                         allAccounts: selection.allAccounts)
            switch result {
            case let .attachment(meta, items): return try command.render(meta: meta, results: items, exitCode: .success)
            case let .accounts(meta, items): return try command.render(meta: meta, results: items, exitCode: .success)
            case let .mailboxes(meta, items): return try command.render(meta: meta, results: items, exitCode: .success)
            case let .emails(meta, items): return try command.render(meta: meta, results: items, exitCode: .success)
            case let .threads(meta, items): return try command.render(meta: meta, results: items, exitCode: .success)
            }
        }
        route.scopeAccount = selection.account ?? operation.queryAccount
        route.allowsAccountScopedEnumeration = true
        return route
    }

    /// A command on the local full-body search index. It reads Mail and writes only Cobblesmith's own index;
    /// updates queue on Mail's Write Lane so two never rebuild the index at once.
    static func mailIndex(_ command: some CobbleCommand, _ operation: MailBodyIndexOperation) -> CommandRoute {
        var route = CommandRoute.host { _, _, host in
            guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
            let service = MailBodyIndexService(config: host.context.config, rule: host.context.scopeRule)
            let (meta, status) = try service.run(operation)
            return try command.render(meta: meta, results: [status], exitCode: .success)
        }
        route.scopeLevel = "r"
        route.lane = { _ in operation == .status ? .concurrent : .serializedWrite(domain: "mail") }
        route.allowsAccountScopedEnumeration = true
        return route
    }
}

struct MailAccountsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "accounts", abstract: "List permitted Mail Accounts.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .accounts }
}

struct MailboxesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mailboxes", abstract: "Inspect Mailboxes.",
                                                   subcommands: [List.self, Get.self], defaultSubcommand: List.self)
    struct List: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(self, selection, operation) }
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .mailboxes(path: nil) }
    }
    struct Get: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(self, selection, operation) }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Mailbox path.") var mailbox: String
        var operation: MailOperation { .mailboxes(path: mailbox) }
    }
}

struct MailSearchCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search Emails by operators, body keywords and quoted phrases.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    @Option(help: "Maximum number of Emails to return.") var limit: Int?
    @Argument(help: "Mail search operators, body keywords and \"quoted phrases\". Use -- before -in:trash.")
    var query: [String]
    var operation: MailOperation { .search(query, limit: limit) }
}

struct MailThreadsCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "threads", abstract: "List Email Threads.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .threads }
}

struct MailDraftsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "drafts", abstract: "Inspect Drafts.",
                                                   subcommands: [List.self, Get.self])
    struct List: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(self, selection, operation) }
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .drafts }
    }

    struct Get: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(self, selection, operation) }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Draft Email ID or Message-ID.") var draftId: String
        @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
        var operation: MailOperation { .draft(draftId, wrap: wrapUntrusted) }
    }
}

struct MailGetCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one local Email body.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email ID or Message-ID.") var emailId: String
    @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
    var operation: MailOperation { .get(emailId, wrap: wrapUntrusted) }
}

struct MailReadBodiesCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "read",
                                                   abstract: "Search and read local Email bodies.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Mail search operators. Use -- before -in:trash.") var query: [String] = []
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    @Option(help: "Maximum number of Emails to return.") var limit = 20
    var operation: MailOperation { .read(query, limit: limit, wrap: wrapUntrusted) }
}

struct MailThreadCommand: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "thread", abstract: "Read an Email Thread.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .mailRead(self, selection, operation) }
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email Thread ID from `cobble mail threads` (numeric conversation ID or `email:<rowID>`).")
    var threadId: String
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    var operation: MailOperation { .thread(threadId, wrap: wrapUntrusted) }
}

struct MailAttachmentsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "attachments", abstract: "Export local attachments.",
                                                   subcommands: [Save.self])
    struct Save: CobbleCommand {
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailRead(self, selection, operation, resolving: operation(host:)) }
        @OptionGroup var selection: MailSelection
        @Argument(help: "Email ID or Message-ID.") var emailId: String
        @Option(help: "Output file path.") var out: String
        @Option(help: "Attachment filename.") var name: String?
        @Option(help: "Attachment part ID.") var part: String?
        var operation: MailOperation { export(to: out) }

        func operation(host: WarmHostInvocation) throws -> MailOperation {
            guard !out.isEmpty, !out.hasSuffix("/"), !out.contains("\0"),
                  !out.split(separator: "/").contains("..") else {
                throw SmithError(code: "unsafe_attachment_destination", message: "Pass a direct output file path.",
                                 exitCode: .usageError)
            }
            return export(to: WarmHostInvocation.resolvePath(out, host: host))
        }

        private func export(to path: String) -> MailOperation {
            .saveAttachment(MailAttachmentRequest(emailID: emailId, output: path, name: name, part: part))
        }
    }
}

struct MailIndexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index", abstract: "Manage the local full-body search index.",
        subcommands: [Status.self, Sync.self, Rebuild.self])

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Report the index without opening the Keychain.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(self, indexOperation) }
        var indexOperation: MailBodyIndexOperation { .status }
    }

    struct Sync: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Index new and newly downloaded Email bodies.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(self, indexOperation) }
        var indexOperation: MailBodyIndexOperation { .sync }
    }

    struct Rebuild: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete the index and build it again.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .mailIndex(self, indexOperation) }
        var indexOperation: MailBodyIndexOperation { .rebuild }
    }
}
