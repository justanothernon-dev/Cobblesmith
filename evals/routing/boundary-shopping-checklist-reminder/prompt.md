---
schema_version: "1.1"
name: boundary-shopping-checklist-reminder
tags: [routing, routing-val]
expected_outcome: skill:reminders
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

Add oat milk and coffee beans to my Groceries reminder list.
