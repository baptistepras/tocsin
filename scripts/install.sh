#!/bin/sh
# Installs the hook (plan step 5.2) and the app (6.1). Copies the binary and tocsin-unhook into Application Support
# under a temporary name, then renames them, so a half-copied binary never sits at the registered path. Runs the
# self-test from the installed path, and only then adds the hook entries to Claude Code's settings. Then copies
# Tocsin.app to ~/Applications, quitting and reopening it if it was running.
# Usage: scripts/install.sh path/to/release/tocsin-hook [path/to/Tocsin.app]
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?usage: scripts/install.sh path/to/tocsin-hook [path/to/Tocsin.app]}"
APP_SOURCE="${2:-}"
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

[ -n "$APP_SOURCE" ] || exit 0
APPS="$HOME/Applications"
TARGET="$APPS/Tocsin.app"
EXECUTABLE="^$TARGET/Contents/MacOS/Tocsin"
mkdir -p "$APPS"
RUNNING=0
if pgrep -qf "$EXECUTABLE"; then
    # The app quits cleanly on SIGTERM; give it 5 seconds
    RUNNING=1
    pkill -TERM -f "$EXECUTABLE" || true
    tries=0
    while pgrep -qf "$EXECUTABLE" && [ "$tries" -lt 50 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
fi
# Copy next to it, then swap, so the app is never half there. Extended attributes are dropped: a quarantine flag
# would stop the app from opening, and the Finder flags iCloud Drive adds fail the signature check.
NEW="$APPS/.Tocsin.app.new.$$"
trap 'rm -rf "$NEW"' EXIT
ditto --noextattr --noqtn "$APP_SOURCE" "$NEW"
xattr -cr "$NEW"
codesign --verify --deep --strict "$NEW"
if [ -e "$TARGET" ]; then
    mv "$TARGET" "$APPS/.Tocsin.app.old.$$"
fi
mv "$NEW" "$TARGET"
rm -rf "$APPS/.Tocsin.app.old.$$"
echo "Installed $TARGET."
if [ "$RUNNING" = "1" ]; then
    open "$TARGET"
else
    echo "Open it from your Applications folder, or with: open \"$TARGET\""
fi
