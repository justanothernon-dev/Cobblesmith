---
schema_version: "1.1"
name: photos-big-videos
tags: [routing, routing-val]
expected_outcome: skill:photos
runs: 3
max_turns: 4
append_system_prompt: "This is a skill-routing check. If an installed skill fits, invoke the Skill tool once and then summarize your next step in one sentence without calling any other tools."
timeout_seconds: 60
allowed_tools: [Skill]
disallowed_tools: [Agent, Bash, Read, Write, Edit, Glob, Grep, WebFetch, WebSearch]
---

Which huge videos in my Apple Photos library are taking up the most storage?
