---
schema_version: "1.1"
name: maps-transit-brooklyn
tags: [routing, routing-train]
expected_outcome: skill:maps
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

How do I get from Penn Station to Prospect Park by subway?
