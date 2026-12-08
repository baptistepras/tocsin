#!/bin/sh
# Sets up or removes the throwaway project used to probe Claude Code hooks
# (plan step 1.2). Hooks go into that project's .claude/settings.local.json
# only; the user-level ~/.claude/settings.json is never touched.
set -eu

PROBE_DIR="${PROBE_DIR:-/tmp/tocsin-probe}"
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# Prints one hook handler for the capture binary.
handler() {
    extra="$1"
    printf '{ "type": "command", "command": "%s/.probe/tocsin-hook", "args": ["--capture", "%s/captures"], "timeout": %s }' \
        "$PROBE_DIR" "$PROBE_DIR" "$extra"
}

case "${1:-}" in
setup)
    swift build --package-path "$REPO_DIR" --product tocsin-hook
    mkdir -p "$PROBE_DIR/.probe" "$PROBE_DIR/.claude" "$PROBE_DIR/captures"
    cp "$REPO_DIR/.build/debug/tocsin-hook" "$PROBE_DIR/.probe/tocsin-hook.tmp"
    mv -f "$PROBE_DIR/.probe/tocsin-hook.tmp" "$PROBE_DIR/.probe/tocsin-hook"

    # PreToolUse is blocking with a huge timeout, as planned for the real hook
    pre="$(handler '86400, "onFailure": "block"')"
    log="$(handler 30)"
    cat > "$PROBE_DIR/.claude/settings.local.json" <<JSON
{
  "hooks": {
    "PreToolUse": [ { "matcher": "*", "hooks": [ $pre ] } ],
    "PostToolUse": [ { "matcher": "*", "hooks": [ $log ] } ],
    "PostToolUseFailure": [ { "matcher": "*", "hooks": [ $log ] } ],
    "PermissionRequest": [ { "matcher": "*", "hooks": [ $log ] } ],
    "PermissionDenied": [ { "matcher": "*", "hooks": [ $log ] } ],
    "Stop": [ { "hooks": [ $log ] } ]
  }
}
JSON

    # Small notebook for the NotebookEdit payload
    cat > "$PROBE_DIR/nb.ipynb" <<'JSON'
{"cells": [{"cell_type": "code", "execution_count": null, "id": "a1", "metadata": {}, "outputs": [], "source": ["print(1)"]}],
 "metadata": {"kernelspec": {"display_name": "Python 3", "language": "python", "name": "python3"}},
 "nbformat": 4, "nbformat_minor": 5}
JSON
    echo "Probe project ready in $PROBE_DIR"
    ;;
teardown)
    rm -rf "$PROBE_DIR"
    echo "Removed $PROBE_DIR"
    ;;
*)
    echo "usage: $0 setup|teardown" >&2
    exit 2
    ;;
esac
