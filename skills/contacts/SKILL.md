---
name: contacts
description: >-
  Find and inspect Apple Contacts cards, review duplicates, and create,
  update, or delete cards with cobble contacts.
  Not for Apple Messages, Calendar Events, Reminders, or Notes.
---

# Contacts

Use `cobble contacts <verb> --help` for flags. All verbs require Contacts access for the `Cobblesmith.app` **Permission Host**. With `--direct`, the calling app needs the grant. Use `cobble doctor` to check access without prompting and `cobble authorize` in an interactive terminal to request it.

## Locate the right Contact Card

- `find <query>` matches substrings of display, given or family name, nickname, or organization without regard to case. It also matches substrings of normalized email addresses and substrings of normalized phone digits. Use the native ID from the compact **Contact Card** and confirm the card before writing if several match.
- `find` defaults to 25 cards in `summary` view. Use `--view full` for given and family names and raw phone text even when it matches the normalized Handle. The top-level `total` counts all matches. When `nextCursor` is present, pass it with `--cursor` for the same query. Use `--limit` to adjust the page size or `--all` to return every match from the start.
- `get <id>` defaults to `full` view and reads the full card, including labeled phones, emails and addresses, URLs, birthday, social profiles, relations, and groups when present. Use `--view summary` for the compact `find` fields. Empty optional fields are omitted. The `note` field requires the restricted Contacts notes entitlement.
- `duplicates` groups cards that share a normalized phone or email **Handle**, with each card's ID and display name. The top-level `cardsScanned` counts all scanned cards. Review potential merges in Apple Contacts. Contact Card lookups stay in `cobble contacts`: the Semantic Index does not hold Contact Cards. For meaning search across Conversations, Events, and other records that mention a person, use `skills/search` (`cobble search`).

## Save changes

- `create` requires a given name, family name, nickname, or organization. It normalizes phone numbers and email addresses and checks for matching existing cards. On `duplicate_contact`, inspect the candidates and update the intended card when appropriate. Pass `--allow-duplicate` only for a deliberate separate card.
- `update <id>` changes the supplied scalar fields. Edit individual values with repeatable pairs `--add-phone` / `--remove-phone`, `--add-email` / `--remove-email`, `--add-url` / `--remove-url`, and `--add-address` / `--remove-address`. Phone, email, and URL fields accept optional `label:` prefixes. An unlabeled removal can match values across labels.
- Quote postal address values as `'[label:]street|city|state|postalCode|country'` with the label omitted or written directly before the street. Keep empty position separators when skipping a middle field. Trailing fields can be omitted. For `--remove-address`, empty fields match any value, so supply enough fields to identify the intended address.
- Writes take effect immediately when validation succeeds. Check the ID and display name with `get` before updating or deleting. Write Receipts appear in `results`. On update, inspect `changedFields` and the `before` and `after` cards.
- `delete <id>` returns `deleted: true` and a pre-delete `card` snapshot of readable fields. To recreate a card, pass its given name, family name, nickname, organization, job title, phones, emails, addresses, URLs, and birthday to `create` as applicable. Restoring `note` requires Apple's restricted Contacts notes entitlement.
- The snapshot preserves read-only fields for inspection. `create` accepts only writable fields, so keep `middleName`, `namePrefix`, `nameSuffix`, `previousFamilyName`, `departmentName`, `socialProfiles`, `relations`, and `groups` out of the command.

| Error | Exit | Recovery |
| --- | --- | --- |
| `usage_error` | `2` | Correct the field format or pagination arguments. |
| `contact_not_found` | `3` | Use `find` to refresh the ID. |
| `contacts_permission_required` | `4` | Grant Contacts access for the app running the command. |
| `duplicate_contact` | `4` | Inspect the matching cards before creating another. |
| `unsupported_entitlement` | `4` | Remove `--note` from the request and handle notes separately in Apple Contacts. |
| `contact_write_unverified` | `5` | Inspect the card in Apple Contacts before retrying. The write may have persisted. |
