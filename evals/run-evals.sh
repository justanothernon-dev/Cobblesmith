#!/usr/bin/env bash
set -euo pipefail

# Runs Cobblesmith Shipped Skill evaluations through Claude Code's native
# `claude plugin eval` harness with a safe, sandbox-compatible recording
# `cobble` stub placed outside `$HOME` and `evals/`.
#
# Examples:
#   bash evals/run-evals.sh routing --runs 1 --max-cost-usd 2
#   bash evals/run-evals.sh routing --tag val --runs 3 --max-cost-usd 5
#   bash evals/run-evals.sh behaviour --runs 1 --max-cost-usd 3

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-all}"
if [[ "$MODE" == "routing" || "$MODE" == "behaviour" || "$MODE" == "all" ]]; then
  shift
fi

STUB_NOTICE="Behaviour cases run scaffold_script to place evals/stub/cobble on PATH inside each run's isolated HOME."
: "$STUB_NOTICE"

COMMON_ARGS=(
  "$REPO_ROOT"
  --trust-plugin
  --no-publish
)

has_tag_flag() {
  for arg in "$@"; do
    if [[ "$arg" == "--tag" || "$arg" == --tag=* ]]; then
      return 0
    fi
  done
  return 1
}

case "$MODE" in
  routing)
    # Single-arm so `tool_used: Skill` is scored directly rather than marked
    # with-only under `--ablation with-without`.
    TAG_ARGS=()
    if ! has_tag_flag "$@"; then
      TAG_ARGS=(--tag routing)
    fi
    exec claude plugin eval "${COMMON_ARGS[@]}" \
      --ablation none \
      "${TAG_ARGS[@]}" \
      "$@"
    ;;
  behaviour)
    TAG_ARGS=()
    if ! has_tag_flag "$@"; then
      TAG_ARGS=(--tag behaviour)
    fi
    exec claude plugin eval "${COMMON_ARGS[@]}" \
      --scaffold \
      --allow-tools "Bash(cobble *)" \
      "${TAG_ARGS[@]}" \
      "$@"
    ;;
  all)
    echo "=== Routing evals (single-arm) ==="
    claude plugin eval "${COMMON_ARGS[@]}" \
      --ablation none \
      --tag routing \
      "$@"
    echo "=== Behaviour evals (with-without ablation) ==="
    claude plugin eval "${COMMON_ARGS[@]}" \
      --scaffold \
      --allow-tools "Bash(cobble *)" \
      --tag behaviour \
      "$@"
    ;;
  *)
    echo "Usage: $0 [routing|behaviour|all] [extra claude plugin eval flags...]" >&2
    exit 2
    ;;
esac
