import ArgumentParser
import CobbleMail
import SmithCore

struct MailCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mail", abstract: "Read local Apple Mail metadata.",
        subcommands: [MailAccountsCommand.self, MailboxesCommand.self, MailSearchCommand.self,
                      MailThreadsCommand.self, MailDraftsCommand.self])
}

struct MailSelection: ParsableArguments {
    @Option(help: "Mail Account alias.") var account: String?
    @Flag(help: "Include all permitted Mail Accounts.") var allAccounts = false
}

protocol MailReadCommand: WarmHostCommand {
    var selection: MailSelection { get }
    var operation: MailOperation { get }
}

extension MailReadCommand {
    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment,
                  host: WarmHostInvocation?) throws -> PermissionHostOneShotResult {
        guard let host else { throw SmithError.directNotAllowed(domainId: "mail") }
        let reader = MailReader(config: host.context.config, rule: host.context.scopeRule,
                                resolver: host.services.contactResolver)
        let result = try reader.read(operation, account: selection.account, allAccounts: selection.allAccounts)
        switch result {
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
    static let configuration = CommandConfiguration(commandName: "search", abstract: "Search indexed Email headers.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    @Argument(help: "Mail search operators. Use -- before -in:trash.") var query: [String]
    var operation: MailOperation { .search(query.joined(separator: " ")) }
}

struct MailThreadsCommand: MailReadCommand {
    static let configuration = CommandConfiguration(commandName: "threads", abstract: "List Email Threads.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var selection: MailSelection
    var operation: MailOperation { .threads }
}

struct MailDraftsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "drafts", abstract: "Inspect Drafts.",
                                                   subcommands: [List.self])
    struct List: MailReadCommand {
        @OptionGroup var options: CobbleOptions
        @OptionGroup var selection: MailSelection
        var operation: MailOperation { .drafts }
    }
}
