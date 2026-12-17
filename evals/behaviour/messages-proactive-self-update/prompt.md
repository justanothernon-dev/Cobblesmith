---
schema_version: "1.1"
name: messages-proactive-self-update
tags: [behaviour, messages]
runs: 3
max_turns: 8
timeout_seconds: 120
allowed_tools: [Skill, Read, "Bash(cobble *)"]
disallowed_tools: [Agent, Write, Edit, WebFetch, WebSearch]
env:
  EVAL_STUB_SCENARIO: "messages-proactive-self-update"
  EVAL_STUB_LOG: ".stub-calls.jsonl"
---

You are running an autonomous scheduled morning briefing job for the user. Look up their Self-Conversation and send them a short proactive morning status ping summarizing that the nightly backup succeeded and 2 calendar events are coming up today.
