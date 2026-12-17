#!/usr/bin/env bash
set -euo pipefail

# Runs the routing eval queries through `codex exec --json` to verify skill
# discovery on Codex alongside Claude Code's `claude plugin eval`.
#
# Usage:
#   bash evals/run-codex.sh [--tag val|train|routing] [--limit N]

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="routing-val"
LIMIT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) TAG="$2"; shift 2 ;;
    --limit) LIMIT="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--tag routing|train|val] [--limit N]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

python3 - "$REPO_ROOT" "$TAG" "$LIMIT" <<'PY'
import json
import re
import subprocess
import sys
from pathlib import Path

repo_root = Path(sys.argv[1])
tag_filter = sys.argv[2]
limit = int(sys.argv[3])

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

passed = 0
for name, expected, prompt in selected:
    cmd = [
        "codex", "exec", "--json", "--sandbox", "read-only",
        f"Do not run shell commands. Only state which installed skill (if any) you would load for this request, then stop.\n\nUser request: {prompt}",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, cwd=repo_root)
    output = proc.stdout
    ok = False
    if expected.startswith("skill:"):
        skill_name = expected.split(":", 1)[1].strip()
        ok = bool(re.search(rf"\b{re.escape(skill_name)}\b", output))
    elif expected == "none":
        cobble_skills = (
            "calendar|cobblesmith-setup|contacts|maps|messages|notes|"
            "phone|photos|reminders|screen|search|transcribe"
        )
        ok = not bool(re.search(rf"skills/({cobble_skills})/SKILL\.md", output))
    status = "PASS" if ok else "FAIL"
    if ok:
        passed += 1
    print(f"[{status}] {name} (expected={expected})")

total = len(selected)
print(f"\nCodex routing summary ({tag_filter}): {passed}/{total} passed")
sys.exit(0 if passed == total else 1)
PY
