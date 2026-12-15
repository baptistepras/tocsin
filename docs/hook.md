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
   - **No answer in time**, or **no app**, prints `ask`. Claude Code then shows its own prompt in the terminal, in every permission mode. The decision is journaled as `timeout-fallback` or `app-unreachable`.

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
