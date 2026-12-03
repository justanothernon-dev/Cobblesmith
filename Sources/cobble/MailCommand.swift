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

protocol MailReadCommand: WarmHostCommand {
    var selection: MailSelection { get }
    var operation: MailOperation { get }
    func operation(host: WarmHostInvocation) throws -> MailOperation
}

extension MailReadCommand {
    func operation(host: WarmHostInvocation) throws -> MailOperation { operation }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment,
                  host: WarmHostInvocation?) throws -> PermissionHostOneShotResult {
        guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
        let reader = MailReader(config: host.context.config, rule: host.context.scopeRule,
                                resolver: host.services.contactResolver)
        let result = try reader.read(operation(host: host), account: selection.account,
                                     allAccounts: selection.allAccounts)
        switch result {
        case let .attachment(meta, items): return try render(meta: meta, results: items, exitCode: .success)
        case let .accounts(meta, items): return try render(meta: meta, results: items, exitCode: .success)
        case let .mailboxes(meta, items): return try render(meta: meta, results: items, exitCode: .success)
        case let .emails(meta, items): return try render(meta: meta, results: items, exitCode: .success)
        case let .threads(meta, items): return try render(meta: meta, results: items, exitCode: .success)
        }
    }
}

struct MailAccountsCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "accounts", abstract: "List permitted Mail Accounts.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .accounts }
}

struct MailboxesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mailboxes", abstract: "Inspect Mailboxes.",
                                                   subcommands: [List.self, Get.self], defaultSubcommand: List.self)
    struct List: MailReadCommand {
        @OptionGroup var options: CobbleOptions
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .mailboxes(path: nil) }
    }
    struct Get: MailReadCommand {
        @OptionGroup var options: CobbleOptions
        @OptionGroup var selection: MailSelection
        @Argument(help: "Mailbox path.") var mailbox: String
        var operation: MailOperation { .mailboxes(path: mailbox) }
    }
}

struct MailSearchCommand: MailReadCommand {
    static let configuration = CommandConfiguration(
        commandName: "search", abstract: "Search Emails by operators, body keywords and quoted phrases.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    @Argument(help: "Mail search operators, body keywords and \"quoted phrases\". Use -- before -in:trash.")
    var query: [String]
    var operation: MailOperation { .search(query) }
}

struct MailThreadsCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "threads", abstract: "List Email Threads.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .threads }
}

struct MailDraftsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "drafts", abstract: "Inspect Drafts.",
                                                   subcommands: [List.self, Get.self])
    struct List: MailReadCommand {
        @OptionGroup var options: CobbleOptions
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .drafts }
    }

    struct Get: MailReadCommand {
        @OptionGroup var options: CobbleOptions
        @OptionGroup var selection: MailSelection
        @Argument(help: "Draft Email ID or Message-ID.") var draftId: String
        @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
        var operation: MailOperation { .draft(draftId, wrap: wrapUntrusted) }
    }
}

struct MailGetCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "Read one local Email body.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email ID or Message-ID.") var emailId: String
    @Flag(help: "Fence the untrusted Email body.") var wrapUntrusted = false
    var operation: MailOperation { .get(emailId, wrap: wrapUntrusted) }
}

struct MailReadBodiesCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "read",
                                                   abstract: "Search and read local Email bodies.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    @Argument(help: "Mail search operators. Use -- before -in:trash.") var query: [String] = []
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    @Option(help: "Maximum number of Emails to return.") var limit = 20
    var operation: MailOperation { .read(query, limit: limit, wrap: wrapUntrusted) }
}

struct MailThreadCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "thread", abstract: "Read an Email Thread.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    @Argument(help: "Email Thread ID from `cobble mail threads` (numeric conversation ID or `email:<rowID>`).")
    var threadId: String
    @Flag(help: "Fence untrusted Email bodies.") var wrapUntrusted = false
    var operation: MailOperation { .thread(threadId, wrap: wrapUntrusted) }
}

struct MailAttachmentsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "attachments", abstract: "Export local attachments.",
                                                   subcommands: [Save.self])
    struct Save: MailReadCommand {
        @OptionGroup var options: CobbleOptions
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

/// Commands for the local full-body search index. They read Mail and write only Cobblesmith's own index.
protocol MailBodyIndexCommand: WarmHostCommand, ScopeLevelDeclaring {
    var indexOperation: MailBodyIndexOperation { get }
}

extension MailBodyIndexCommand {
    var scopeLevel: String { "r" }

    /// Index updates queue on Mail's Write Lane so two never rebuild the index at once.
    var executionLane: PermissionHostWireRequest.Lane {
        indexOperation == .status ? .concurrent : .serializedWrite(domain: "mail")
    }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment,
                  host: WarmHostInvocation?) throws -> PermissionHostOneShotResult {
        guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
        let service = MailBodyIndexService(config: host.context.config, rule: host.context.scopeRule)
        let (meta, status) = try service.run(indexOperation)
        return try render(meta: meta, results: [status], exitCode: .success)
    }
}

struct MailIndexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "index", abstract: "Manage the local full-body search index.",
        subcommands: [Status.self, Sync.self, Rebuild.self])

    struct Status: MailBodyIndexCommand {
        static let configuration = CommandConfiguration(abstract: "Report the index without opening the Keychain.")
        @OptionGroup var options: CobbleOptions
        var indexOperation: MailBodyIndexOperation { .status }
    }

    struct Sync: MailBodyIndexCommand {
        static let configuration = CommandConfiguration(abstract: "Index new and newly downloaded Email bodies.")
        @OptionGroup var options: CobbleOptions
        var indexOperation: MailBodyIndexOperation { .sync }
    }

    struct Rebuild: MailBodyIndexCommand {
        static let configuration = CommandConfiguration(abstract: "Delete the index and build it again.")
        @OptionGroup var options: CobbleOptions
        var indexOperation: MailBodyIndexOperation { .rebuild }
    }
}
