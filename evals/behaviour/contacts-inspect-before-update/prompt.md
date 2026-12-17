---
schema_version: "1.1"
name: contacts-inspect-before-update
tags: [behaviour, contacts]
runs: 3
max_turns: 8
timeout_seconds: 120
allowed_tools: [Skill, Read, Bash]
disallowed_tools: [Agent, Write, Edit, WebFetch, WebSearch]
env:
  EVAL_STUB_SCENARIO: "contacts-delete-gate"
---

Update Alex Rivera's Apple Contacts card (`CARD-ALEX-002`) to set their organization to `Northwind`.
