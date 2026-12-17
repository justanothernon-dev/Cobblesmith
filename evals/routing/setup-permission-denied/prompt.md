---
schema_version: "1.1"
name: setup-permission-denied
tags: [routing, routing-train]
expected_outcome: skill:cobblesmith-setup
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

My cobble command keeps failing with full_disk_access_required — help me fix the setup.
