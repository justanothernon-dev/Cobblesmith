---
schema_version: "1.1"
name: boundary-voicemail-export-audio
tags: [routing, routing-val]
expected_outcome: skill:phone
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

Export the raw audio file from voicemail A1B2C3D4-E5F6-4789-ABCD-0123456789AB to ./vm.amr.
