# Journal format

Tocsin's journals are JSON Lines files: one JSON object per line, appended and never rewritten. They live in `~/Library/Application Support/Tocsin/logs/`, with one folder per month in your time zone (`logs/2026-12/`).

| File | What it holds |
| --- | --- |
| `all.jsonl` | Every Bash event. |
| `files-web.jsonl` | Events of the other tools: `Write`, `Edit`, `MultiEdit`, `NotebookEdit`, `WebFetch`, `WebSearch`, and `Read` (or a search) that hit a secret. |
| `red.jsonl`, `orange.jsonl`, `yellow.jsonl` | Every event of that level, from any tool. A normal event goes to none of them. |

So a red `git push` is written to `all.jsonl` and `red.jsonl`, and a red edit of `/etc/hosts` to `files-web.jsonl` and `red.jsonl`.

## Writing

Several hooks can write at the same moment (parallel tool calls, several terminals, subagents). Each line is written whole, under an exclusive `flock` on the file, so lines never interleave. A writer waits at most 2 seconds for the lock, then gives up on that file and still writes the others. A test runs 20 processes writing 200 lines each, and checks that no line is torn or lost.

If a writer dies in the middle of a line, the next writer starts on a new line, so only that one line is damaged. Readers skip lines that are not valid entries. Files are created readable by you only (`0600`), and folders `0700`.

Months older than the retention setting (6 months by default) are removed whole: with 6 months, on any day of December 2026, the folders from June 2026 on are kept.

## Entries

Keys are snake_case and sorted. A key without a value is left out. Slashes in paths are not escaped.

```json
{"command":"git push origin main","cwd":"/Users/you/proj","description":"Push the fix","event":"pre","id":"5D1C3A8E-6F0B-8A4C-9E1D-2B7F4C6A1E33","level":"red","permission_mode":"default","project_name":"proj","project_root":"/Users/you/proj","prompt_id":"…","rules":[{"culprit":"git push","level":"red","rule_id":"git.push"}],"run_in_background":false,"session_id":"…","sudo":false,"timestamp":"2026-12-08T14:03:12.345+01:00","tool_name":"Bash","tool_use_id":"toolu_01…","transcript_path":"/Users/you/.claude/projects/…/….jsonl"}
```

### Every event

| Key | Meaning |
| --- | --- |
| `id` | The entry's UUID. |
| `timestamp` | ISO 8601 with milliseconds and your time zone's offset. |
| `event` | `pre` (the call is about to run), `decision` (what happened to a red call) or `post` (the call finished, or started in the background). |
| `ref` | For `decision` and `post`: the `id` of the call's `pre` event. |
| `session_id`, `tool_use_id`, `prompt_id`, `permission_mode`, `transcript_path`, `cwd` | From Claude Code's hook payload. |
| `agent_id`, `agent_type` | Present when a subagent made the call. |
| `project_name`, `project_root` | The project: the nearest folder above `cwd` holding `.git`, else `cwd`. |
| `tool_name` | `Bash`, `Write`, `Read`, `WebFetch`… |
| `command` | Bash: the command. |
| `file_path` | File tools and secret reads: the file. |
| `url` | WebFetch: the address. |
| `query` | WebSearch: the search. |
| `level` | `red`, `orange`, `yellow` or `normal`. |
| `issues` | Problems met while handling the event, such as a damaged settings file. |

The `pre` event's `id` is derived from `session_id` and `tool_use_id` (a version 8 UUID). The hook processes that write the `decision` and `post` events later can therefore fill in `ref` without reading the journal.

### Pre events

| Key | Meaning |
| --- | --- |
| `description` | Bash: Claude's short description of the command. |
| `run_in_background` | Bash: whether Claude ran it as a background task. |
| `sudo` | Bash: whether a command runs through `sudo` or `doas`. |
| `rules` | What matched: `rule_id`, `level`, `culprit` (the words to highlight; for a script, with its file and line, such as `train.py:42 rm`), `note` (such as "dynamic command, not analyzable") and `locked: true` for tool protection. |
| `allowed_by` | For an orange call: the "always allow" entries that cover it. |

### Decision events

| Key | Meaning |
| --- | --- |
| `decision` | `allow`, `deny`, `ask` (the hook fell back to Claude Code's prompt in the terminal) or `not-executed` (after a fallback, the call never ran). |
| `decision_source` | `user` (in the banner), `always-allow`, `timeout-fallback`, `app-unreachable`, `terminal` (answered in the terminal after a fallback) `hook-error` (the hook failed and answered `ask`) or `protections-off` (protections are off: the red call did not wait, and Claude Code's own permissions decided). |
| `wait_ms` | How long the hook waited for the decision. |

A red call has its `ask` decision, then, once the answer in the terminal is known, a second decision with the source `terminal`: `allow` (it ran), `deny` (refused at the prompt) or `not-executed`. [hook.md](hook.md) explains how the hook finds out. An orange call has no decision event: its pre event carries `allowed_by`.

### Post events

| Key | Meaning |
| --- | --- |
| `exit_code` | 0 on success; from the `Exit code N` line of a failure. |
| `duration_ms` | As reported by Claude Code. For a background task, this is the launch time only. |
| `interrupted` | Whether the command was interrupted. |
| `background_task_id`, `background_output_path` | For a background task: its id and the file its output goes to. No event marks its end. |

A post event has the level of its pre event. When the pre event cannot be found, the call is classified again, and `issues` says so.
