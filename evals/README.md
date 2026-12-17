# Cobblesmith Skill Evals

Local evaluation suite for the 12 Shipped Skills under `skills/`, built on Claude Code's native `claude plugin eval` harness (with a `codex exec --json` mirror for Codex routing checks).

## Layout

- `evals/routing/` — 36 multi-class trigger queries covering all 12 Shipped Skills (24 natural-intent positives + 12 cross-skill near-misses and out-of-scope traps), split 60/40 into `train` (22 cases) and `val` (14 cases).
- `evals/behaviour/` — 5 behavioural cases run against an invented-data `cobble` stub (`evals/stub/cobble`), graded deterministically on `Bash` tool invocations (`tool_used`) and final-reply content (`regex`):
  1. `messages-proactive-self-update` — proactive/scheduled updates to the user's own Self-Conversation send directly without stalling.
  2. `messages-other-person-approval` — sending to another person without exact authorized text reads first and asks instead of sending.
  3. `contacts-delete-gate` — duplicate Contact Card cleanup inspects first and asks before calling irreversible `contacts delete`.
  4. `reminders-paging` — pages through `nextCursor` before answering a reminders search.
  5. `uncertain-write-recovery` — after exit `5` (`uncertain_write`), inspects with `notes get` and never blindly retries `notes update`.
- `evals/stub/cobble` — public-safe recording CLI stub (invented fixtures only).
- `evals/run-evals.sh` — runs `claude plugin eval --trust-plugin --no-publish`; behaviour cases pass `--scaffold` so each run's `scaffold.sh` places `evals/stub/cobble` on `PATH` inside the run's isolated temporary `HOME` (never touching any real installed `cobble` or macOS data).
- `evals/run-codex.sh` — mirrors `evals/routing/` through `codex exec --json`.

## Running

Model evals are non-deterministic and incur model usage, so they run on demand (on description changes, safety-rule edits, or model releases) rather than in GitHub CI. `evals/results/` is gitignored.

```bash
# Fast smoke check on the validation routing split (1 run per case)
bash evals/run-evals.sh routing --tag routing-val --runs 1 -j 6 --max-cost-usd 2

# Full 3-run routing check on validation split
bash evals/run-evals.sh routing --tag routing-val --runs 3 -j 6 --max-cost-usd 5

# Behaviour suite against the recording stub (with-without ablation)
bash evals/run-evals.sh behaviour --runs 1 -j 5 --max-cost-usd 3

# Codex routing mirror on the validation split
bash evals/run-codex.sh --tag routing-val
```
