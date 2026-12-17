#!/usr/bin/env bash
set -euo pipefail

# Runs Cobblesmith Shipped Skill evaluations through Claude Code's native
# `claude plugin eval` harness.
#
# Stages `.claude-plugin/`, `skills/`, and `evals/` (excluding `evals/results/`)
# into a clean temporary plugin directory so Swift `.build/` checkouts (>20,000
# files) never trip `claude plugin eval`'s directory-entry limit.
#
# Examples:
#   bash evals/run-evals.sh routing --runs 1 -j 8 --max-cost-usd 5
#   bash evals/run-evals.sh routing --tag routing-val --runs 3 -j 8 --max-cost-usd 5
#   bash evals/run-evals.sh behaviour --runs 1 -j 5 --max-cost-usd 3

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-all}"
if [[ "$MODE" == "routing" || "$MODE" == "behaviour" || "$MODE" == "all" ]]; then
  shift
fi

STAGE_DIR="$(mktemp -d /tmp/cobble-eval-plugin.XXXXXX)"
cleanup() {
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

cp -R "$REPO_ROOT/.claude-plugin" "$STAGE_DIR/.claude-plugin"
cp -R "$REPO_ROOT/skills" "$STAGE_DIR/skills"
mkdir -p "$STAGE_DIR/evals"
for item in README.md routing behaviour stub; do
  if [[ -e "$REPO_ROOT/evals/$item" ]]; then
    cp -R "$REPO_ROOT/evals/$item" "$STAGE_DIR/evals/$item"
  fi
done

has_flag() {
  local target="$1"
  shift
  for arg in "$@"; do
    if [[ "$arg" == "$target" || "$arg" == "$target="* ]]; then
      return 0
    fi
  done
  return 1
}

TIMESTAMP="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
DEFAULT_OUT="$REPO_ROOT/evals/results/$TIMESTAMP"

COMMON_ARGS=(
  "$STAGE_DIR"
  --trust-plugin
  --no-publish
)

if ! has_flag "--output-dir" "$@"; then
  mkdir -p "$DEFAULT_OUT"
  COMMON_ARGS+=(--output-dir "$DEFAULT_OUT")
fi

case "$MODE" in
  routing)
    # Single-arm so `tool_used: Skill` is scored directly rather than marked
    # with-only under `--ablation with-without`.
    TAG_ARGS=()
    if ! has_flag "--tag" "$@"; then
      TAG_ARGS=(--tag routing)
    fi
    claude plugin eval "${COMMON_ARGS[@]}" \
      --ablation none \
      ${TAG_ARGS[@]+"${TAG_ARGS[@]}"} \
      "$@"
    ;;
  behaviour)
    TAG_ARGS=()
    if ! has_flag "--tag" "$@"; then
      TAG_ARGS=(--tag behaviour)
    fi
    claude plugin eval "${COMMON_ARGS[@]}" \
      --scaffold \
      --allow-tools Bash \
      ${TAG_ARGS[@]+"${TAG_ARGS[@]}"} \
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
      --allow-tools Bash \
      --tag behaviour \
      "$@"
    ;;
  *)
    echo "Usage: $0 [routing|behaviour|all] [extra claude plugin eval flags...]" >&2
    exit 2
    ;;
esac
