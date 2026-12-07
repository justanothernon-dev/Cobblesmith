---
name: mail
description: Reads and searches Apple Mail Accounts, Mailboxes, Emails, Email Threads, Drafts, and cached attachments through the `cobble mail` CLI on macOS. Use to list Mail Accounts or Mailboxes, search Email headers or locally indexed bodies, read full Emails or Email Threads, inspect Drafts, export cached attachments, or maintain the local body search index. Not for Apple Messages (`skills/texting`), Mail writes (creating Drafts, triage, or sending), or server-only provider operations.
---

# Mail

`cobble mail <verb> --help` lists every flag. Commands run through the signed `Cobblesmith.app` Permission Host and keep reads passive without launching Mail.app or triggering OS consent prompts. Parse stdout as one JSON document. Lists, lookups, and attachment receipts use a `results` array with one item per line. `index status`, `index sync`, and `index rebuild` return a flat object with `present` and any available `storeVersion`, `watermarkRowId`, and `pendingCount`. Fatal failures return `{"error": {...}}`.

When the Mail index is more than one hour out of date, reads still exit `0` and put `syncedAt`, `newestDateReceived` when known, and `warnings` on the first line. Check `cobble doctor` for the full passive `indexFreshness` diagnostic.

## Verbs (Phase 1 read-only)

- **Inventory:** `accounts`, `mailboxes` (and `mailboxes get <mailbox>`) — returns physical (`kind: "physical"`) and server-synced label (`kind: "label"`) Mailboxes with Apple Mail's trigger-maintained `totalCount` and `unreadCount`.
- **Metadata triage:** `search <query>`, `threads`, `drafts list`. Search and threads return up to 25 rows by default. Use `--limit <n>` or `--all` to change the cap. Searches made only of operators, single words, and phrases of up to two words never open `.emlx` files. A quoted phrase of three or more words, or a keyword longer than 20 characters, opens each candidate's local `.emlx` to confirm the match.
- **Body reads (reads local `.emlx` / `.partial.emlx`):** `get <email-id>`, `read <query> [--limit <n>]` (searches and returns full Email bodies in one command, e.g. `cobble mail read --all-accounts --limit 1 --wrap-untrusted "from:..."`), `thread <thread-id>`, `drafts get <draft-id>`. Pass `--wrap-untrusted` to fence untrusted Email bodies against prompt injection.
- **Cached attachments:** `attachments save <email-id> --out <path> [--name <filename>] [--part <part-id>]` — extracts inline `.emlx` parts or cached local attachment files via atomic writes, refusing protected Apple containers and symlink escapes.
- **Local full-body search index:** `index status`, `index sync`, `index rebuild` — maintains a Cobblesmith-owned, Keychain-keyed contentless SQLite FTS5 index (`0600`, excluded from backups, zero readable text on disk) over locally downloaded `.emlx` files.

## Account isolation and Scope Tokens

- Mail requires the `mail:r` rung of the four-part scope ladder (`mail:r` -> `mail:draft` -> `mail:rw` -> `mail:send`). A Scope Token granting `mail:r` with zero Mail Accounts fails closed (`scope_denied`).
- `--direct` is refused outright (`direct_not_allowed`) and `config.json` `direct: true` is ignored so Mail reads never bypass Permission Host v2 account isolation.
- Configure Mail Account aliases under `mail.accounts` in `~/.config/cobble/config.json`. Every SQLite query filters by permitted Mail Account inside `Envelope Index` before rows leave SQLite, and every returned item carries its `account` alias.
- When a caller can access more than one Mail Account, pass `--account <alias>` (or `account:<alias>` in a search query) or explicit `--all-accounts`; omitting both exits `2` with `account_required`.

## Search query grammar

`cobble mail search` (and `cobble mail read`) accepts the common mail operator subset plus bare keywords and quoted phrases:

- **State & flags:** `is:unread`, `is:read`, `is:starred`, `is:flagged`, `has:attachment`.
- **People & subjects:** `from:<name-or-handle>`, `to:<name-or-handle>` (matches both shared **Contact Resolution** handles and Apple Mail sender/recipient display names and address substrings), `subject:<text>`.
- **Dates (Unix 1970 seconds):** `after:YYYY-MM-DD`, `before:YYYY-MM-DD`, `newer_than:<n><d|w|m|y>`, `older_than:<n><d|w|m|y>`.
- **Containers & scope:** `mailbox:<path>`, `label:<path>` (alias for `mailbox:`, querying physical Mailboxes and server-synced `labels` joins), `account:<alias>`, and `-in:trash` (place `--` before `-in:trash` so the flag parser treats it as a query token).
- **Full-body keywords:** Bare words and `"quoted phrases"` query the local contentless FTS5 index and intersect candidate row IDs with permitted Mail Accounts inside `Envelope Index`. Before the index covers the selected Mail Accounts, body search fails with `mail_body_index_not_ready` (`retrySafe: true`): run `cobble mail index sync`, then search again. `mail read --limit` counts only Emails whose body confirms the phrase.
- **Fail-fast unknown operators:** Any unsupported `key:value` operator exits `2` with `unsupported_search_operator` pointing to Mail.app or a provider-native mail connector instead of returning a silent zero-hit.

## Identifiers, download state, and error recovery

- **Identifiers and views:** Emails carry a store-scoped `emailId` such as `V10:42`. `get`, `drafts get`, and `attachments save` accept that ID or the RFC `internetMessageId` available in the `full` view. `search` and `drafts list` default to `summary`, which clips long previews at 160 Characters and marks clipped results with `summaryTruncated: true`. Use `--view full` for the Message-ID and the full preview. Participants have `handle` and optional `name`. Missing `unread` and `flagged` mean `false`, and missing `recipients` means an empty list.
- **Download honesty:** `get`, `drafts get`, `read`, and `thread` default to `full`. They report `bodyDownloaded` (including `false`) and `bodyState` (`complete`, `partialAttachments`, or `bodyNotDownloaded`). When `body` is present it replaces the preview. `--view summary` returns metadata for those commands. Full single-target `get` and `drafts get` fail with `body_not_downloaded` when no `.emlx` file exists on disk. `attachments save` fails with `attachment_not_downloaded` when an attachment is unavailable locally.
- **Missing `-shm` (`mail_index_not_ready`, `retrySafe: true`):** When Mail.app is shut down cleanly and `Envelope Index-shm` is absent, reads fail closed rather than falling back to `immutable=1`. Ask the user to open Mail.app so it refreshes the WAL index, or check `cobble doctor` for passive Mail diagnostics (`fullDiskAccess`, `storeVersion`, `storePresent`, `walMode`, `shmPresent`, `indexFreshness`, `bodyIndex`).

## Explicit boundaries and escape hatch

- **Not for Apple Messages:** Use `skills/texting` (`cobble messages`) for iMessage and SMS Conversations. For cross-domain meaning search or on-device triage classification, use `skills/search` (`cobble search`, `cobble classify`).
- **No writes in Phase 1:** Creating or editing Drafts, moving/archiving/trashing/flagging Emails, and sending, replying, or forwarding are out of scope in Phase 1; handle those in Mail.app or a provider-native mail connector until write support ships.
- **Server-only operations (escape hatch):** Hand these directly to **Mail.app or a provider-native mail connector** (such as a Gmail API, Microsoft Graph, or JMAP integration): body search over never-downloaded historical server mail, server-side label administration/colors/filters, provider-only settings or emoji reactions, provider web-UI URLs, and fetching uncached bodies or attachments while Mail.app is closed.
