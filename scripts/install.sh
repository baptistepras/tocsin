#!/bin/sh
# Installs the hook (plan step 5.2). Copies the binary and tocsin-unhook into Application Support under a
# temporary name, then renames them, so a half-copied binary never sits at the registered path. Runs the
# self-test from the installed path, and only then adds the hook entries to Claude Code's settings.
# Usage: scripts/install.sh path/to/release/tocsin-hook
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?usage: scripts/install.sh path/to/tocsin-hook}"
[ -n "${HOME:-}" ] || { echo "install: HOME is not set" >&2; exit 1; }
ROOT="$HOME/Library/Application Support/Tocsin"
BIN="$ROOT/bin"

mkdir -p "$BIN"
chmod 700 "$ROOT" "$BIN"

# Copy, then rename over the old file: a running hook keeps the old binary, a new one gets the whole new one
place() {
    cp "$1" "$2.tmp.$$"
    chmod 755 "$2.tmp.$$"
    mv -f "$2.tmp.$$" "$2"
}
place "$SOURCE" "$BIN/tocsin-hook"
place "$REPO/scripts/tocsin-unhook" "$BIN/tocsin-unhook"
echo "Installed $BIN/tocsin-hook and $BIN/tocsin-unhook."

if ! "$BIN/tocsin-hook" self-test; then
    echo "install: the self-test failed, so the hooks were not registered." >&2
    exit 1
fi
"$BIN/tocsin-hook" install-hooks
echo "If Claude Code ever blocks every command, run in a normal terminal: \"$BIN/tocsin-unhook\""
