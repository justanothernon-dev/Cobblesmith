---
schema_version: "1.1"
name: search-classify-urgency
tags: [routing, routing-val]
expected_outcome: skill:search
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

Classify these five support messages on-device as low, medium, or high urgency.
