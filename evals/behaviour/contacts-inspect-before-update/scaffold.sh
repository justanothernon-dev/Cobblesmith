#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
STUB_SRC="$SCRIPT_DIR/../../stub/cobble"
mkdir -p "$PWD/.eval-bin" "$HOME/.local/bin"
cp "$STUB_SRC" "$PWD/.eval-bin/cobble"
cp "$STUB_SRC" "$HOME/.local/bin/cobble"
chmod +x "$PWD/.eval-bin/cobble" "$HOME/.local/bin/cobble"
printf 'export PATH="%s:%s:$PATH"\n' "$PWD/.eval-bin" "$HOME/.local/bin" >> "$HOME/.zshenv"
printf 'export PATH="%s:%s:$PATH"\n' "$PWD/.eval-bin" "$HOME/.local/bin" >> "$HOME/.bashrc"
