# Claude Code hook behavior, as observed

What Claude Code actually sends to hooks and does with their answers, measured on Claude Code **2.1.337** (macOS 27.0.1) on 2026-12-08 (plan step 1.2). Where this differs from the [hooks documentation](https://code.claude.com/docs/en/hooks), this file wins for Tocsin, and the difference is called out.

Real payloads, anonymized, are in [`Tests/fixtures/payloads/`](../Tests/fixtures/payloads/).

## How it was measured

`tocsin-hook --capture <dir>` saves every stdin payload to a file. For a Bash command, a marker in the command picks the answer (`PROBE_ALLOW`, `PROBE_ASK`, `PROBE_DENY`, `PROBE_CRASH`, `PROBE_EXIT1`, `PROBE_SLEEP`, `PROBE_SLEEP_<seconds>`). `scripts/hook-probe.sh setup` builds a throwaway project in `/tmp/tocsin-probe` whose `.claude/settings.local.json` registers the capture binary on `PreToolUse` (matcher `*`, `timeout: 86400`, `onFailure: "block"`), `PostToolUse`, `PostToolUseFailure`, `PermissionRequest`, `PermissionDenied` and `Stop`. Sessions were then run in each permission mode, and the session transcripts were read to confirm what the user saw. To repeat it after a Claude Code update: `sh scripts/hook-probe.sh setup`, then the same prompts.

## Answers and permission modes

| Hook answer | Result |
|---|---|
| no output, exit 0 | No decision: Claude Code's normal permission flow applies. |
| `permissionDecision: "deny"` | Blocked. Claude sees `PreToolUse:Bash hook error: <reason>`. |
| `permissionDecision: "ask"` | The terminal prompt appears, **in every mode**, see below. |
| crash (SIGABRT) | Blocked because of `onFailure: "block"`: `failed; blocking because onFailure is "block"`, `No stderr output`. |
| exit 1 with stderr | Blocked the same way, with the stderr text shown. |
| sleep 5 s, then no output | Claude Code waits, then runs the command. |
| binary missing | Blocked: `ENOENT: no such file or directory, posix_spawn '<path>'`. A `Stop` hook pointing to the missing binary shows `Stop hook failed` without blocking anything. |

**`ask` prompts in all six modes.** In `default`, `acceptEdits`, `plan`, `auto`, `bypassPermissions` and `dontAsk`, a `PermissionRequest` event fired right after the hook's `ask`, and the transcript recorded the user's answer as `permissionDecision: {"decision": "accept", "source": "user_temporary", "grantScope": "once", "reasonCode": "hook:PreToolUse"}`. The docs left `bypassPermissions` open and say `dontAsk` auto-denies prompts. In practice both prompt.

**Consequence for Tocsin:** the fallback (timeout, app unreachable, internal error) is `ask` in every mode. No mode-dependent `deny` is needed.

**Refusing in the terminal interrupts the whole turn.** Claude receives `The user doesn't want to proceed with this tool use…` followed by `[Request interrupted by user for tool use]`, and the turn ends. No `PostToolUse`, no `PostToolUseFailure`, no `PermissionDenied` (that one is for auto-mode classifier denials) and **no `Stop`** fire. The refusal is only visible in the transcript, as a `tool_result` with `is_error: true` for that `tool_use_id`, and `toolUseResult: "User rejected tool use"`.

**Consequence for Tocsin:** a fallback that got no PostToolUse(Failure) is resolved at the session's next `UserPromptSubmit`, `Stop` or `SessionEnd`, by looking up the `tool_use_id` in the transcript tail: rejected in the terminal, or not executed.

## Emergency exit

With the binary missing, every Bash call was blocked. Running `scripts/tocsin-unhook` on the settings file from a normal terminal unblocked **the running session**: the next command ran without restarting Claude Code. Settings files are reloaded live.

## Timeout

`"timeout": 86400` is accepted without complaint, and a 5 s hook is waited for. **Verified in 5.1:** a hook running longer than the default 600 s is waited for. In the probe project, `echo PROBE_SLEEP_660` made the hook sleep 660 s; the call was written at 16:22:34.772 UTC, and its result, a success, at 16:33:35.369 UTC. The blocking timeout setting therefore keeps its 86,340 s maximum.

## Common fields

Every event carried: `session_id`, `transcript_path`, `cwd`, `scratchpad_dir`, `prompt_id`, `permission_mode`, `effort` (`{"level": "high"}`) and `hook_event_name`.

- Tool events add `tool_name`, `tool_input` and `tool_use_id`. **`PermissionRequest` has no `tool_use_id`**, but adds `permission_suggestions` (sometimes empty).
- Inside a subagent, `agent_id` and `agent_type` are present (for example `general-purpose`, `web-fetch`). They are absent in the main session.
- **Paths are fully resolved.** Claude was launched from `/tmp/tocsin-probe`, yet `cwd` and every `file_path` came as `/private/tmp/tocsin-probe/…`. Tocsin must compare paths after resolving symlinks, on both sides (project root, safe paths, protected paths).
- `transcript_path` is `~/.claude/projects/<cwd with / replaced by ->/<session_id>.jsonl`.

## Tool inputs

| Tool | `tool_input` fields seen |
|---|---|
| Bash | `command`, `description` (always present in practice), `run_in_background: true` only when set (absent otherwise). No `timeout`. |
| Write | `file_path`, `content` |
| Edit | `file_path`, `old_string`, `new_string`, `replace_all` |
| NotebookEdit | `notebook_path` (not `file_path`), `cell_id`, `new_source` (plus `cell_type`, `edit_mode` when relevant) |
| Read | `file_path` (plus `offset`, `limit` when used) |
| WebFetch | `url`, `prompt` |
| WebSearch | `query`, `mode` |
| Agent | `description`, `prompt`, `subagent_type` |
| ToolSearch | `query`, `max_results` |

**Tools that do not exist in this version:** `Grep`, `Glob`, `MultiEdit`. In the main session, `WebFetch` is not available either. It only runs inside the `web-fetch` subagent, so it arrives with `agent_type: "web-fetch"`. Tocsin keeps these names in its matchers (harmless), but secret detection relies on `Read` and on shell commands (`cat`, `grep`, `find`, …).

`PreToolUse` with matcher `*` also fires for `Agent` and `ToolSearch`. Tocsin's real matchers list tool names explicitly, so they do not.

## Tool results

- **Bash success:** `PostToolUse` with `tool_response` = `stdout`, `stderr`, `interrupted`, `isImage`, `noOutputExpected`, plus `duration_ms` at the top level. There is no exit code; success means exit 0.
- **Bash failure:** `PostToolUseFailure` instead, with `error` = `"Exit code 1\nls: /nonexistent-dir: No such file or directory"`, `is_interrupt` and `duration_ms`. The exit code is the number on the first line.
- **Bash in the background:** `PostToolUse` fires **at launch** (`duration_ms: 18`), with `backgroundTaskId` (for example `"bxvp4lifq"`) and `backgroundOutputPath` (a file under `/private/tmp/claude-<uid>/<project>/<session>/tasks/`). **No hook fires when the task ends.** Its exit status shows up only in Claude Code's own UI. Tocsin logs the task id and output path, and shows the task as running until a process scan says otherwise.
- **Write:** `type` (`create` or `update`), `filePath`, `content`, `structuredPatch`, `originalFile` (`null` for a new file).
- **Edit:** `filePath`, `oldString`, `newString`, `originalFile`, `structuredPatch`.
- **NotebookEdit:** `new_source`, `old_source`, `cell_id`, `edit_mode`, `notebook_path`, `original_file`.

## Stop

`Stop` carries `stop_hook_active`, `background_tasks` (empty here: the background task had already finished), `session_crons` and **`last_assistant_message`**, Claude's full final reply for the turn. **To capture later:** the shape of a `background_tasks` entry, when a task is still running at the end of a turn. Tocsin will log it naturally once it runs.

## Transcript (for "Claude's last message", SPEC 3.4)

- One JSON object per line. Message lines have `type` `user` or `assistant` and a `message.content` array of `text`, `tool_use` and `tool_result` blocks. Many other line types exist (`attachment`, `api-request`, `api-request-blob`, `data-flow-records`, `last-prompt`, `ai-title`, `file-history-snapshot`, `system`, …), and some are very large (`api-request-blob` holds the whole request).
- Assistant text and tool calls are written as **separate lines**: a `text` block line, then a `tool_use` block line.
- **The tool call is already in the transcript when PreToolUse runs.** The `tool_use` line for `echo PROBE_DENY` was written at 12:28:40.081 UTC, and the hook started at 12:28:40.095 UTC.
- `timestamp` values are UTC (`…Z`).
- **Consequence for Tocsin:** read backwards from the end, find the `tool_use` block with the hook's `tool_use_id`, then the nearest earlier `assistant` line with a `text` block. Skip other line types without parsing them, and cap the bytes read, because single lines can be very large.
- User lines that are not tool results are typed prompts (`promptSource: "typed"` or `"queued"`), compaction summaries (`isCompactSummary`) and interruptions (`[Request interrupted by user for tool use]`). Each starts a new turn, so the search for Claude's text stops there.
- **A subagent's calls are not in the session's transcript.** They are in `<session>/subagents/agent-<agent_id>.jsonl`, next to it (the payload's `transcript_path` still names the session's file). Found in 5.1, on the 1.2 probe session.
- Implemented by `TranscriptReader` (`Sources/TocsinCore/Transcript.swift`).

## Timing

Between the capture hook starting (PreToolUse) and the next hook starting (`PermissionRequest`), about 30 ms passed. That includes Claude Code's own overhead and a debug build writing a file, so the 30 ms budget for non-red events looks reachable. It will be measured properly in step 5.1.
