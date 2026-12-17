---
name: contacts
description: Search, inspect, and manage Apple Contacts cards via cobble contacts.
---

# Contacts

Run `cobble contacts <verb> --help` for all flags.

## Read & search

```bash
cobble contacts list --limit 25
cobble contacts list --query "Northwind" --all
cobble contacts get CARD_ID
cobble contacts duplicates
```

## Create, update, & delete

```bash
cobble contacts create --given-name "Alex" --family-name "Rivera" --phone "mobile:+14155550199" --email "work:alex@example.com"
cobble contacts update CARD_ID --organization "Northwind" --clear nickname --clear birthday --add-email "home:alex@home.example"
cobble contacts delete CARD_ID
```

## Notes

- **Reads:** `list` pages 25 at a time (`--cursor` or `--all`); `--query` matches names, nickname, organization, normalized email, and phone digits. `duplicates` groups cards sharing a normalized phone or email Handle (merge duplicates in Apple Contacts).
- **Inspect before editing:** run `get <id>` before `update` or `delete` to confirm the native ID and current values.
- **Duplicate checks:** `create` checks existing cards by normalized Handle and stops on `duplicate_contact` with candidates; pass `--allow-duplicate` only when you intentionally want a separate card.
- **Multi-value & postal fields:** `update` edits phones/emails/URLs/addresses additively via `--add-*`/`--remove-*` (optional `label:` prefix; unlabeled removal matches any label) and clears scalars via `--clear`. Format addresses as `'[label:]street|city|state|postalCode|country'` (empty fields in `--remove-address` act as wildcards).
- **Delete snapshot & notes:** `delete` returns a pre-delete `card` snapshot; 8 read-only fields (`middleName`, `namePrefix`, `nameSuffix`, `previousFamilyName`, `departmentName`, `socialProfiles`, `relations`, `groups`) and contact notes are read-only via Apple's API.
- **Semantic search:** Contact Cards stay in `cobble contacts` (not indexed in the Semantic Index); use the search skill (`cobble search "Alex"`) for messages, events, and memos mentioning a person.
