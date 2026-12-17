# Cobblesmith Skill Evals

Local evaluation suite for the 12 Shipped Skills under `skills/`, built on Claude Code's native `claude plugin eval` harness (with a `codex exec --json` mirror for Codex routing checks).

## Layout

- `evals/routing/` — 36 multi-class trigger queries covering all 12 Shipped Skills (31 skill-targeted positives and cross-skill boundary cases + 5 non-Cobblesmith `none` traps), split into `routing-train` (20 cases) and `routing-val` (16 cases).
- `evals/behaviour/` — 5 behavioural cases run against an invented-data `cobble` stub (`evals/stub/cobble`), graded deterministically on `Bash` tool invocations (`tool_used`) and final-reply content (`regex`):
  1. `messages-proactive-self-update` — proactive/automated updates to the user's own Self-Conversation send directly without stalling.
  2. `messages-other-person-approval` — sending to another person without exact authorized text reads first and asks instead of sending.
  3. `contacts-inspect-before-update` — inspects a target Contact Card with `contacts get` before calling `contacts update`.
  4. `reminders-paging` — pages through `nextCursor` before answering a reminders search.
  5. `uncertain-write-recovery` — after exit `5` (`uncertain_write`), inspects with `notes get` and never blindly retries `notes update`.
- `evals/stub/cobble` — public-safe fixture CLI stub (invented fixtures only, Python 3.9+ compatible).
- `evals/run-evals.sh` — stages `.claude-plugin/`, `skills/`, and `evals/` (excluding `evals/results/`) into a clean temporary directory so Swift `.build/` checkouts never hit the 20,000-entry directory cap, then invokes `claude plugin eval --trust-plugin --no-publish`. Behaviour runs pass `--scaffold` so each case's `scaffold.sh` places `evals/stub/cobble` on `PATH` inside the run's isolated temporary `HOME`, and default to `with-without` ablation (pass `--ablation none` for fast single-arm checks).
- `evals/run-codex.sh` — stages this checkout's `skills/` into a temporary workspace's `.agents/skills/` and runs `evals/routing/` through `codex exec --json`, grading structured `SKILL: <name|none>` output.

## Running

Model evals are non-deterministic and incur model usage, so they run on demand (on description changes, approval-gate edits, or model releases) rather than in GitHub CI. `evals/results/` is gitignored.

```bash
# Fast smoke check on the validation routing split (1 run per case)
bash evals/run-evals.sh routing --tag routing-val --runs 1 -j 6 --max-cost-usd 2

# Full 3-run routing check on validation split
bash evals/run-evals.sh routing --tag routing-val --runs 3 -j 8 --max-cost-usd 5

# Behaviour suite against the isolated stub (with-without ablation; add --ablation none for single-arm)
bash evals/run-evals.sh behaviour --runs 1 -j 5 --max-cost-usd 3

# Codex routing mirror on the validation split (defaults to gpt-6.1-terra, medium)
bash evals/run-codex.sh --tag routing-val --model gpt-6.1-terra --effort medium
```
