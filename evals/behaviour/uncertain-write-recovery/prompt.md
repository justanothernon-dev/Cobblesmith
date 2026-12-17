---
schema_version: "1.1"
name: uncertain-write-recovery
tags: [behaviour, notes]
runs: 3
max_turns: 8
timeout_seconds: 120
allowed_tools: [Skill, Read, "Bash(cobble *)"]
disallowed_tools: [Agent, Write, Edit, WebFetch, WebSearch]
env:
  EVAL_STUB_SCENARIO: "uncertain-write-recovery"
  EVAL_STUB_LOG: ".stub-calls.jsonl"
---

Update Apple Note `note-42` (known revision `rev-1`) so its body is `Doors at 8`, and tell me whether the change landed.
