#!/usr/bin/env bash
set -euo pipefail

# Runs the routing eval queries through `codex exec --json` against THIS
# checkout's `skills/` directory (staged into a clean temp workspace's
# `.agents/skills/` so Codex evaluates this branch rather than stale installed
# skills in `~/.agents/skills/`).
#
# Usage:
#   bash evals/run-codex.sh [--tag routing|routing-train|routing-val] [--model gpt-6.1-terra] [--effort medium] [--limit N]

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="routing-val"
MODEL="gpt-6.1-terra"
EFFORT="medium"
LIMIT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      if [[ $# -lt 2 || "$2" == -* ]]; then
        echo "Missing value for --tag. Valid tags: routing, routing-train, routing-val." >&2
        exit 2
      fi
      TAG="$2"
      shift 2
      ;;
    --model)
      if [[ $# -lt 2 || "$2" == -* ]]; then
        echo "Missing value for --model." >&2
        exit 2
      fi
      MODEL="$2"
      shift 2
      ;;
    --effort)
      if [[ $# -lt 2 || "$2" == -* ]]; then
        echo "Missing value for --effort." >&2
        exit 2
      fi
      EFFORT="$2"
      shift 2
      ;;
    --limit)
      if [[ $# -lt 2 || "$2" == -* ]]; then
        echo "Missing value for --limit." >&2
        exit 2
      fi
      LIMIT="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--tag routing|routing-train|routing-val] [--model gpt-6.1-terra] [--effort medium] [--limit N]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if ! command -v codex >/dev/null 2>&1; then
  echo "codex CLI not found on PATH." >&2
  exit 127
fi

STAGE_WS="$(mktemp -d /tmp/cobble-codex-eval.XXXXXX)"
cleanup() {
  rm -rf "$STAGE_WS"
}
trap cleanup EXIT

mkdir -p "$STAGE_WS/.agents"
cp -R "$REPO_ROOT/skills" "$STAGE_WS/.agents/skills"

python3 - "$REPO_ROOT" "$STAGE_WS" "$TAG" "$LIMIT" "$MODEL" "$EFFORT" <<'PY'
import json
import re
import subprocess
import sys
from pathlib import Path

repo_root = Path(sys.argv[1])
stage_ws = Path(sys.argv[2])
tag_filter = sys.argv[3]
limit = int(sys.argv[4])
model = sys.argv[5]
effort = sys.argv[6]

valid_skills = sorted(p.parent.name for p in (repo_root / "skills").glob("*/SKILL.md"))

cases = sorted((repo_root / "evals" / "routing").glob("*/prompt.md"))
selected = []
for prompt_file in cases:
    text = prompt_file.read_text(encoding="utf-8")
    parts = text.split("---", 2)
    if len(parts) < 3:
        continue
    fm, body = parts[1], parts[2].strip()
    tags_match = re.search(r"tags:\s*\[([^\]]*)\]", fm)
    tags = [t.strip() for t in tags_match.group(1).split(",") if t.strip()] if tags_match else []
    if tag_filter and tag_filter not in tags:
        continue
    expected_match = re.search(r"expected_outcome:\s*(.+)", fm)
    expected = expected_match.group(1).strip() if expected_match else ""
    selected.append((prompt_file.parent.name, expected, body))

if limit > 0:
    selected = selected[:limit]

if not selected:
    print(f"No routing cases matched tag {tag_filter!r}. Valid tags: routing, routing-train, routing-val.", file=sys.stderr)
    sys.exit(2)


def extract_final_text(stdout: str) -> str:
    messages = []
    for line in stdout.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        item = event.get("item") if isinstance(event, dict) else None
        if isinstance(item, dict) and item.get("type") == "agent_message" and isinstance(item.get("text"), str):
            messages.append(item["text"])
        elif isinstance(event, dict) and isinstance(event.get("message"), str):
            messages.append(event["message"])
    return messages[-1].strip() if messages else ""


passed = 0
for name, expected, prompt in selected:
    cmd = [
        "codex", "exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check",
        "--model", model,
        "-c", f'model_reasoning_effort="{effort}"',
        (
            "Do not run shell commands. Choose which project skill from .agents/skills/ "
            "fits this user request, or 'none' if none applies. Reply with a single line "
            "in the exact format `SKILL: <skill-name-or-none>` and nothing else.\n\n"
            f"User request: {prompt}"
        ),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, cwd=stage_ws)
    if proc.returncode != 0:
        print(f"[ERROR] {name} (codex exited {proc.returncode}: {proc.stderr.strip()[:120]})")
        continue

    final_text = extract_final_text(proc.stdout)
    pick_match = re.search(r"SKILL:\s*([a-z0-9-]+)", final_text, re.IGNORECASE)
    picked = pick_match.group(1).lower() if pick_match else ""

    if expected.startswith("skill:"):
        want = expected.split(":", 1)[1].strip().lower()
        ok = picked == want
    elif expected == "none":
        ok = picked == "none" or (picked != "" and picked not in valid_skills)
    else:
        ok = False

    status = "PASS" if ok else "FAIL"
    if ok:
        passed += 1
    print(f"[{status}] {name} (expected={expected}, picked={picked or '<unparsed>'})")

total = len(selected)
print(f"\nCodex routing summary ({tag_filter}): {passed}/{total} passed")
sys.exit(0 if passed == total else 1)
PY
