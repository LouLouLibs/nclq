#!/bin/bash
# install.sh — Build nclq and install to ~/.local/bin/
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LOCAL_BIN="$HOME/.local/bin"

# ── Build ────────────────────────────────────────────────
echo "Building nclq..."
cd "$PROJECT_DIR"
dune build

BINARY="$PROJECT_DIR/_build/default/bin/main.exe"
if [[ ! -f "$BINARY" ]]; then
    echo "Error: build failed — $BINARY not found" >&2
    exit 1
fi

echo "  Built: $BINARY"

# ── Install binary ───────────────────────────────────────
mkdir -p "$LOCAL_BIN"

cp "$BINARY" "$LOCAL_BIN/nclq"
chmod +x "$LOCAL_BIN/nclq"
echo "  Installed: $LOCAL_BIN/nclq"

# ── Verify ───────────────────────────────────────────────
if "$LOCAL_BIN/nclq" --help >/dev/null 2>&1; then
    echo "  Verified: nclq --help works"
else
    echo "  Warning: nclq --help failed. Check your PATH includes $LOCAL_BIN" >&2
fi

# ── Check nickel ─────────────────────────────────────────
if command -v nickel >/dev/null 2>&1; then
    echo "  nickel found: $(which nickel)"
else
    echo "  Warning: nickel not found on PATH. nclq requires nickel to run." >&2
fi

echo ""
echo "nclq installed successfully."
