# Journal format

Tocsin's journals are JSON Lines files: one JSON object per line, appended and never rewritten. They live in `~/Library/Application Support/Tocsin/logs/`, with one folder per day inside one folder per month, in your time zone (`logs/2026-12/2026-12-18/`). A past day's files may be compressed with gzip (`all.jsonl.gz`); `gunzip -c` or `zcat` reads them.

| File | What it holds |
| --- | --- |
| `all.jsonl` | Every Bash event. |
| `files-web.jsonl` | Events of the other tools: `Write`, `Edit`, `MultiEdit`, `NotebookEdit`, `WebFetch`, `WebSearch`, and `Read` (or a search) that hit a secret. |
| `red.jsonl`, `orange.jsonl`, `yellow.jsonl` | Every event of that level, from any tool. A normal event goes to none of them. |

So a red `git push` is written to `all.jsonl` and `red.jsonl`, and a red edit of `/etc/hosts` to `files-web.jsonl` and `red.jsonl`.

## Writing

Several hooks can write at the same moment (parallel tool calls, several terminals, subagents). Each line is written whole, under an exclusive `flock` on the file, so lines never interleave. A writer waits at most 2 seconds for the lock, then gives up on that file and still writes the others. A test runs 20 processes writing 200 lines each, and checks that no line is torn or lost.

If a writer dies in the middle of a line, the next writer starts on a new line, so only that one line is damaged. Readers skip lines that are not valid entries. Files are created readable by you only (`0600`), and folders `0700`.

## Retention and compression

The app keeps the journals within the Logs settings when it starts and when the Mac wakes, with no timer:

- **Retention** (6 months by default; 1 to 120 hours, days, weeks or months): a day's folder is deleted once the day ended longer ago than the retention, so at least that much history stays. With 6 months, on December 18 at noon, June 17 goes and June 18 stays. A month folder left empty goes too.
- **Compression** (off by default): when on, each journal of a past day that ended longer ago than the delay becomes `name.jsonl.gz`, and the plain file is removed once the compressed one is in place. Today is never compressed. A line written later to a compressed day (a clock change) joins the compressed copy at the next pass. Readers read the compressed copy, then the plain file.
- **Compression comes strictly before deletion.** A delay that is not surely shorter than the retention is refused by the settings: the longest the delay can be (a month as 31 days) must be shorter than the shortest the retention can be (a month as 28 days). Keep 3 days with compress after 48 hours is accepted; keep 1 month with compress after 4 weeks is refused, since February has exactly 4 weeks. A file edited by hand with such a pair keeps compression off, and the Logs page says so.

Journals written before daily folders (`logs/2026-12/all.jsonl`, up to version 0.1.0-dev of December 18, 2026) are split into days by the first pass, each line by its timestamp; readers read them until then.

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

### Follow-ups are compact

`decision` and `post` events are written with their own keys only: `id`, `timestamp`, `event`, `ref`, `tool_name` and `level` (which route the line to its journals), `tool_use_id` (to find it by hand), and the keys of the tables below, with `issues`. The rest (command, session, project…) is in the `pre` event, which readers join through `ref`. A post event whose pre event was not found keeps every key. The live messages to the app still carry every key. Journals written before December 18, 2026 hold full follow-ups.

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
