---
name: contacts
description: >-
  Reads, searches, and edits Apple Contacts with cobble contacts. Use when the
  user asks for someone's phone number, email, address, birthday, or duplicate
  cards, or wants to add, update, or delete a Contact Card. Not for Apple
  Messages.
---

# Contacts

Use `cobble contacts <verb> --help` for the full flag list. Every verb requires Contacts access for the `Cobblesmith.app` **Permission Host** (or the calling app under `--direct`), and prints one JSON document with `results` (plus line-1 `total`, `nextCursor`, or `cardsScanned` when applicable), or `{"error": {...}}` on failure. Check access without prompting via `cobble doctor`, or request it interactively with `cobble authorize`.

## Read Contact Cards and duplicates

```bash
cobble contacts list --limit 25
cobble contacts list --query "Northwind" --all
cobble contacts get CARD_ID
cobble contacts duplicates
```

- `list` returns compact **Contact Cards**, 25 per page with a top-level `total`. Omit `--query` to list the whole address book, or pass `--query` for case-insensitive substring matches across names, nickname, organization, normalized email, or phone digits. Pass `nextCursor` to `--cursor` with the same `--query`, or pass `--all` to return every match from the start.
- `get <id>` returns the full **Contact Card** with empty optional fields and blank labels omitted. Each phone item carries one `value` (E.164 when valid, raw string otherwise).
- `duplicates` groups **Contact Cards** that share a normalized phone or email **Handle**, reporting `cardsScanned` on line 1. Review merges in Apple Contacts.
- Contact Card lookups stay in `cobble contacts` because the **Semantic Index** does not store Contact Cards; use the search skill (`cobble search "<query>"`) to search Conversations, Events, and other records that mention a person.

## Create, update, and delete Contact Cards

```bash
cobble contacts create --given-name "Alex" --family-name "Rivera" --phone "mobile:+14155550199" --email "work:alex@example.com"
cobble contacts update CARD_ID --organization "Northwind" --clear nickname --clear birthday --add-email "home:alex@home.example"
cobble contacts delete CARD_ID
```

- Inspect the target **Contact Card** with `get` before updating or deleting so you confirm the native ID and current values. Because `delete` has no undo and drops 8 read-only fields, confirm the target card with the user before deleting unless they gave an exact request. Writes take effect immediately once validation passes, and **Write Receipts** appear in `results`.
- `create` requires at least one of `--given-name`, `--family-name`, `--nickname`, or `--organization`. It normalizes phone and email **Handles** and checks existing cards first; on `duplicate_contact`, inspect the returned candidates and update the existing card instead, passing `--allow-duplicate` only for a deliberate separate card.
- `update <id>` changes supplied scalar fields, clears scalar fields with repeatable `--clear given-name|family-name|nickname|organization|job-title|birthday`, and edits multi-value fields additively with repeatable `--add-*` / `--remove-*` pairs (`phone`, `email`, `url`, `address`). Phone, email, and URL inputs accept optional `label:` prefixes; an unlabeled removal matches across labels. Inspect `changedFields`, `before`, and `after` in the **Write Receipt**.
- Quote postal addresses as `'[label:]street|city|state|postalCode|country'`, keeping empty `|` separators for skipped middle fields and omitting trailing empty fields. For `--remove-address`, empty fields act as wildcards, so supply enough fields to match only the intended postal address.
- `delete <id>` returns `deleted: true` and a pre-delete `card` snapshot of readable fields. To recreate a card from that snapshot, pass only writable fields (`givenName`, `familyName`, `nickname`, `organizationName`, `jobTitle`, `phones`, `emails`, `addresses`, `urls`, `birthday`) to `create`; read-only fields (`middleName`, `namePrefix`, `nameSuffix`, `previousFamilyName`, `departmentName`, `socialProfiles`, `relations`, `groups`) are preserved only for inspection. Contact notes are managed in Apple Contacts directly because writing them requires Apple's restricted App Store entitlement.

| Error | Exit | Recovery |
| --- | --- | --- |
| `usage_error` | `2` | Fix flag syntax, `--clear` conflicts, birthday format (`YYYY-MM-DD` or `--MM-DD`), or cursor mismatch. |
| `contact_not_found` | `3` | Run `cobble contacts list` to refresh the Contact Card ID. |
| `contacts_permission_required` | `4` | Grant Contacts access for the app running `cobble`. |
| `duplicate_contact` | `4` | Inspect the returned candidates and update the existing card, or pass `--allow-duplicate` deliberately. |
| `contact_write_unverified` | `5` | **Uncertain Write** — inspect the Contact Card in Apple Contacts before retrying. |
