---
name: contacts
description: Search, inspect, and manage Apple Contacts cards via cobble contacts.
---

# Contacts

Run `cobble contacts <verb> --help` for all flags.

## Read & search

```bash
cobble contacts list --limit 25                             # 25/page (--cursor or --all)
cobble contacts list --query "Northwind" --all              # matches name, nickname, org, email, phone digits
cobble contacts get CARD_ID                                 # full card; inspect before update or delete
cobble contacts duplicates                                  # cards sharing a phone or email Handle (merge in Apple Contacts)
```

## Create, update, & delete

```bash
cobble contacts create --given-name "Alex" --family-name "Rivera" --phone "mobile:+14155550199" --email "work:alex@example.com"  # checks duplicate_contact (--allow-duplicate overrides)
cobble contacts update CARD_ID --organization "Northwind" --clear nickname --clear birthday --add-email "home:alex@home.example" # --add-*/--remove-* for multi-value (optional label:), --clear for scalars
cobble contacts delete CARD_ID                              # returns pre-delete `card` snapshot
```

## Notes

- **Inspect before editing:** run `get <id>` before `update` or `delete` to confirm the native ID and current values.
- **Addresses & read-only fields:** format `--add-address`/`--remove-address` as `'[label:]street|city|state|postalCode|country'` (empty parts act as wildcards on remove); 8 fields (`middleName`, `namePrefix`, `nameSuffix`, `previousFamilyName`, `departmentName`, `socialProfiles`, `relations`, `groups`) and contact notes are read-only in Apple Contacts.
- **Cross-app search:** Contact Cards stay in `cobble contacts` (not in the Semantic Index); use the search skill (`cobble search "Alex"`) for texts, events, and memos mentioning a person.
