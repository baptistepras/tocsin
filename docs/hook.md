# The hook

`tocsin-hook` is the small binary Claude Code runs for each hook event (SPEC 3.1). It reads the event's JSON on standard input, and its exit status is always 0. It answers only a red PreToolUse, by printing a `permissionDecision`. For every other event it prints nothing, so Claude Code goes on as it would without Tocsin.

It reads `rules.json`, `allowlist.json` and `settings.json` itself on each call ([storage](storage.md)), so it works without the app. It writes the [journals](log-format.md) and sends every entry it writes to the app over the [socket](ipc-protocol.md), without waiting.

## PreToolUse

1. The call is classified with the rules (SPEC 4 and 5). Paths are compared with symlinks resolved.
2. A red call is checked against "always allow". When every red reason is covered, it becomes orange.
3. Ordinary reads and other tools (`Agent`, `ToolSearch`, MCP tools) stop here: they are not journaled. A `Read` that hits a secret is.
4. A call that is not red is journaled and sent to the app. The hook prints nothing.
5. A red call is journaled, then sent to the app as a `decision_request`. The hook waits for the answer for as long as the blocking timeout set in `settings.json` (120 s by default; 0 means 86,340 s, just under the hook's 86,400 s timeout in Claude Code's settings):
   - **Allow** in the app prints `allow` ("Allowed by the user in Tocsin").
   - **Deny** prints `deny` ("Denied by the user in Tocsin"), which Claude sees.
   - **No answer in time**, **no app**, or an app that answers with an error, prints `ask`. Claude Code then shows its own prompt in the terminal, in every permission mode. The decision is journaled as `timeout-fallback` or `app-unreachable`. The reason says which: "got no answer in the app in time", "the Tocsin app is not running", or "the Tocsin app could not ask you: …". The app sends that error when you close a red banner with ×, so the terminal asks at once.

The answer looks like this:

```json
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"Tocsin flagged this call as red (git push), and the Tocsin app is not running."}}
```

## When the hook itself fails

Anything the hook can catch ends in `ask`, never in a silent allow. The cause is journaled, with the source `hook-error`. This covers a payload that is not JSON and a tool input missing its required field. Damaged files are not errors: the defaults apply, and the problem is noted in the entry's `issues`. For a damaged `allowlist.json`, that means no entry applies, so the call stays red. A crash, which the hook cannot catch, is handled by `onFailure: "block"` on the hook entry: Claude Code blocks the call.

## Answers given in the terminal

After an `ask`, the call is kept in `pending/` (one small file per call) until the hook learns what you did in the terminal (SPEC 3.2.8):

- **You allowed it:** the call runs, and its PostToolUse settles it as `allow`, source `terminal`.
- **You refused it:** no hook fires at all. The session's next `UserPromptSubmit`, `Stop` or `SessionEnd` looks the call up in the transcript ([`TranscriptReader`](../Sources/TocsinCore/Transcript.swift)):

| In the transcript | Journaled as |
| --- | --- |
| a result: the call ran | `allow` |
| refused at the prompt (`User rejected tool use`) | `deny` |
| blocked by another hook | `not-executed`, with that issue |
| no result yet | kept at `UserPromptSubmit`; `not-executed` at `Stop` and `SessionEnd`, since the turn is over |
| not found | kept, until `SessionEnd` gives `not-executed` |

A subagent's calls are looked up in its own transcript (`<session>/subagents/agent-<id>.jsonl`). A call left pending for more than 7 days is settled as `not-executed` by the next session that settles its own calls. Each call is settled once, even when two hook processes try at the same time.

## PostToolUse and PostToolUseFailure

The post event points at the call's pre event, and takes its level. It holds the exit code (0 after PostToolUse; after a failure, read from the `Exit code N` line), the duration, whether the command was interrupted, and a background task's id and output file. If the pre event cannot be found in the end of this month's or last month's journal (a call made before Tocsin was installed), the call is classified again, and that is noted in `issues`.

## Speed

Non-red events must take under 30 ms (SPEC 13). `make bench` runs the release binary as Claude Code does, one process per event, on the payloads captured in step 1.2. On an Apple silicon Mac, p95 is 7 to 17 ms, depending on the event. The first run after a build takes about 0.2 s, while macOS loads the new binary.

## Options

- `tocsin-hook --version` prints the version.
- `tocsin-hook --root <folder>` uses another folder than `~/Library/Application Support/Tocsin/`. Tests and `make bench` use it. It is an argument, not an environment variable, so a project's settings cannot redirect the hook to another allowlist.
- `tocsin-hook --capture <folder>` records raw payloads ([hook-behavior.md](hook-behavior.md)).

## Installing and removing the hooks

`make install` copies the release binary and `tocsin-unhook` to `~/Library/Application Support/Tocsin/bin/` (under a temporary name, then renamed), runs `tocsin-hook self-test` from there, and only then runs `tocsin-hook install-hooks`. `make uninstall` runs `uninstall-hooks` (or `tocsin-unhook` if the binary does not run), checks that the settings no longer mention `tocsin-hook`, and only then deletes the files, after `Tocsin --uninstall-cleanup` has removed the launch-at-login item.

The app carries the same binary in `Tocsin.app/Contents/Helpers/` and `tocsin-unhook` in `Contents/Resources/`. Its Install and Repair buttons (welcome screen and General page) copy them into `bin/` the same way, run the self-test, and only then add the entries. Its Uninstall button follows `make uninstall`'s order. While it runs, the app watches the settings file and `bin/` with kernel file events, self-tests the binary after each change, and warns, with Repair and Remove the hooks, when the entries are gone or changed or when they point to a binary that is missing or fails.

- `install-hooks` adds Tocsin's entries to `~/.claude/settings.json` (`$CLAUDE_CONFIG_DIR/settings.json` when that variable is set), after the groups already there. It replaces older Tocsin entries, and changes nothing when the current ones are in place. It refuses to register a binary that is missing.
- `uninstall-hooks` removes every handler whose `command` contains `tocsin-hook`, and the groups and events left empty by that. `tocsin-unhook` does the same without the binary, and writes the same file.
- `check-hooks` says whether the entries are installed, outdated or missing, and whether the binary is there. It exits 0 only when both are fine.
- `self-test` runs the hook on a normal and a red command in a throwaway folder, and reports problems in the real rules, allowlist and settings files.
- `--settings <file>` makes the first three work on another file.

Each change prints a diff and keeps the previous file as `settings.json.tocsin-backup-<date>`. A file that is not valid JSON, or whose `hooks` is not an object, is left untouched. Keys keep their order and numbers keep their form, so removing the hooks gives back the file as it was before the install.

The entries:

| Event | Matcher | Timeout | On failure |
|---|---|---|---|
| `PreToolUse` | `Bash\|Write\|Edit\|MultiEdit\|NotebookEdit\|Read\|Grep\|Glob\|WebFetch\|WebSearch` | 86400 s | block |
| `PostToolUse`, `PostToolUseFailure` | `Bash` | 30 s | (default) |
| `UserPromptSubmit`, `Stop`, `SessionEnd` | none | 30 s | (default) |

Each handler is `{"type": "command", "command": "<path to tocsin-hook>", "args": ["hook"]}`. With `args`, Claude Code starts the binary directly, without a shell, so the space in `Application Support` needs no quoting.
