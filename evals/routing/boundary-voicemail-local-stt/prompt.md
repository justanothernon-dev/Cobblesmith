---
schema_version: "1.1"
name: boundary-voicemail-local-stt
tags: [routing, routing-train]
expected_outcome: skill:transcribe
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

Voicemail 11111111-2222-4333-8444-555555555555 has no Apple transcript — transcribe its audio locally.
