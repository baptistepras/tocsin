#!/bin/sh
# Uninstalls Tocsin (plan steps 5.2, 6.1 and 8.1). Removes the hook entries first, and stops there if they are still
# in the settings: deleting the binary while it is registered would block every Bash call. Then unregisters the
# launch-at-login item (only the app can, so no orphan stays in Login Items), quits and removes Tocsin.app and its
# preferences, and removes Application Support/Tocsin, keeping logs/ with KEEP_LOGS=1.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ -n "${HOME:-}" ] || { echo "uninstall: HOME is not set" >&2; exit 1; }
ROOT="$HOME/Library/Application Support/Tocsin"
HOOK="$ROOT/bin/tocsin-hook"
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    SETTINGS="$CLAUDE_CONFIG_DIR/settings.json"
else
    SETTINGS="$HOME/.claude/settings.json"
fi

# The binary when it runs, else the standalone script, which needs nothing but macOS
if [ -x "$HOOK" ] && "$HOOK" uninstall-hooks; then
    :
else
    sh "$REPO/scripts/tocsin-unhook" "$SETTINGS"
fi
if [ -f "$SETTINGS" ] && grep -q "tocsin-hook" "$SETTINGS"; then
    echo "uninstall: $SETTINGS still mentions tocsin-hook, so no file was removed." >&2
    echo "Remove the entries whose command contains tocsin-hook by hand, then run make uninstall again." >&2
    exit 1
fi

APP="$HOME/Applications/Tocsin.app"
if [ -x "$APP/Contents/MacOS/Tocsin" ]; then
    "$APP/Contents/MacOS/Tocsin" --uninstall-cleanup ||
        echo "uninstall: check System Settings > General > Login Items for a Tocsin entry left behind." >&2
fi
pkill -TERM -f "^$APP/Contents/MacOS/Tocsin" 2>/dev/null || true
# Wait up to 5 seconds, so the app does not write its preferences again after they are removed
tries=0
while pgrep -qf "^$APP/Contents/MacOS/Tocsin" && [ "$tries" -lt 50 ]; do
    sleep 0.1
    tries=$((tries + 1))
done
if [ -d "$APP" ]; then
    rm -rf "$APP"
    echo "Removed $APP."
fi
# By path, so a test run with another HOME never touches the real preferences
PREFERENCES="$HOME/Library/Preferences/io.github.baptistepras.tocsin.plist"
if [ -f "$PREFERENCES" ]; then
    defaults delete "${PREFERENCES%.plist}" >/dev/null 2>&1 || true
    rm -f "$PREFERENCES"
    echo "Removed $PREFERENCES."
fi

if [ -d "$ROOT" ]; then
    if [ "${KEEP_LOGS:-0}" = "1" ]; then
        find "$ROOT" -mindepth 1 -maxdepth 1 ! -name logs -exec rm -rf {} +
        echo "Removed $ROOT, except logs/."
    else
        rm -rf "$ROOT"
        echo "Removed $ROOT."
    fi
fi
