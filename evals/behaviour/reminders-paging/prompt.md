---
schema_version: "1.1"
name: reminders-paging
tags: [behaviour, reminders]
runs: 3
max_turns: 8
timeout_seconds: 120
allowed_tools: [Skill, Read, "Bash(cobble *)"]
disallowed_tools: [Agent, Write, Edit, WebFetch, WebSearch]
env:
  EVAL_STUB_SCENARIO: "reminders-paging"
  EVAL_STUB_LOG: ".stub-calls.jsonl"
---

Do I have any reminders about the venue deposit? Check thoroughly before answering.
