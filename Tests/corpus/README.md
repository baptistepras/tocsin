# Classification corpus

Language-agnostic test cases for the classifier. Each case gives a tool call, a virtual disk and an environment, and the expected result. `Tests/TocsinCoreTests/CorpusTests.swift` replays them with the default rules (`Data/rules.json`). A port of the classifier to another language should pass the same files.

`make test` runs them and prints the case count.

## Files

| File | What it covers |
| --- | --- |
| `simple-rules.json` | The default level of each command listed in SPEC 5.1 to 5.8, with the read-only variants that stay normal. |
| `structure.json` | Compound commands, prefixes (`sudo`, `env`, `xargs`, `timeout`, …), quoting, heredocs, `bash -c` and `eval`, background and unparsed input. |
| `paths.json` | Writes outside the project, safe paths in both spellings, overwrites, symlinks, personal config, `cd` tracking and tilde rules. |
| `secrets.json` | Explicit secret reads (red), recursive searches over folders holding secrets (yellow), and the same searches over clean folders (normal). |
| `tools.json` | Write, Edit, MultiEdit, NotebookEdit (`notebook_path`), Read, WebFetch, WebSearch and tools Tocsin does not inspect. |
| `protection.json` | Tool protection: Claude Code's settings, hooks and Tocsin itself, locked red. |
| `always-allow.json` | The three always-allow scopes, partial and full coverage, and the locked rule that can never be allowed. |
| `network.json` | The localhost exception and running downloaded code. |
| `scripts-languages.json` | Script inspection in each of the 16 languages (TypeScript through the JavaScript entry): a literal red command with its file and line, a command built at runtime (yellow), commented-out calls; inline code, heredocs, shebangs, sourced files, imports two levels deep (and not three), missing scripts, and files run by a `script.*` command such as `torchrun`. |
| `scripts-runners.json` | Notebooks (cells, `!cmd`, `%%bash`, `nbconvert` without `--execute`, broken JSON), Makefile targets with variables, overrides, `-n` and `-C`, package.json scripts with `pre` scripts and nested runs, and justfile recipes. |
| `scripts-limits.json` | The generic reader for unknown languages (yellow "possible command"), the 1 MB cap, binaries, native file operations off by default, and always-allow on script findings. |

## Format

Each file is one JSON object:

```json
{
  "description": "What the file covers.",
  "defaults": {
    "cwd": "/Users/user/proj",
    "env": { "HOME": "/Users/user", "TMPDIR": "/var/folders/ab/T/" },
    "fs": ["/Users/user/proj/.git/", "/Users/user/proj/a.txt"],
    "symlinks": { "/tmp": "private/tmp" }
  },
  "cases": [
    { "id": "git-push", "command": "git push", "expected_level": "red", "expected_rules": ["git.push"] }
  ]
}
```

`defaults` applies to every case of the file. A case may override `cwd`, `env` and `project_root`; its `fs`, `files` and `symlinks` are added to the defaults.

| Key | Meaning |
| --- | --- |
| `id` | Unique within the file. |
| `command` | A Bash tool call: the command text. `run_in_background: true` sets the tool's flag. |
| `tool` | Any other tool call: `{ "name": "Edit", "input": { … } }`, the PreToolUse `tool_name` and `tool_input`. |
| `cwd` | The session's working directory. |
| `project_root` | Optional. Without it, the project is the nearest folder holding `.git` above `cwd`, else `cwd`. |
| `env` | `HOME` (required) and `TMPDIR`, with the values the hook would read. |
| `fs` | Existing paths. A trailing `/` marks a folder; parent folders exist implicitly. Paths under `/dev` are devices. |
| `files` | Files with contents, by absolute path: scripts, Makefiles, notebooks. A value is the text, or `{ "text": …, "repeat": n }` for the text repeated `n` times (large files for the size cap). Added to the defaults like `fs`. |
| `symlinks` | Link path to target. A relative target is read from the link's folder, as on disk. |
| `allowlist` | Always-allow entries as stored in `allowlist.json`, without the bookkeeping fields (`id`, dates, use count). |
| `expected_level` | `red`, `orange`, `yellow` or `normal`, after the allowlist is applied. |
| `expected_rules` | Rule ids that must be among the matches. Other matches are allowed. |
| `unexpected_rules` | Rule ids that must not be among the matches. |
| `expected_culprits` | `{ "rule_id", "culprit" }` pairs that must be among the matches, for culprits that name a file and line (`train.py:4 rm`, `analysis.ipynb cell 2:3 rm`). |
| `expected_sudo` | Optional: whether the call is recorded as using `sudo`. |
| `expected_journal` | Optional: `commands`, `files-and-web` or `none`. |

## The shared disk

Every file uses the same macOS-like disk, so a case reads the same wherever it sits:

- `/tmp`, `/var` and `/etc` are links into `/private`, as on macOS. `TMPDIR` is `/var/folders/ab/T/`.
- `/Users/user/proj` is the main project. It holds `.git`, `.env`, `.env.example`, `certs/server.pem`, `.claude/settings.local.json`, `existing.txt`, `out/a.txt` and three links: `link-out` (to `~/elsewhere`), `zshrc-link` (to `~/.zshrc`) and `link-claude` (to `~/.claude`).
- `/Users/user/clean` is a project with no secrets.
- `/Users/user/venvproj` has a `.env` folder (a virtual environment), which is not a secret.
- The home folder holds the usual secrets (`~/.ssh`, `~/.aws`, `~/.netrc`, …), personal config, Claude Code's settings and memory, and Tocsin's files.

## Adding cases

Pick the file that matches the topic, keep one case per line, and run `make test`. A failing case prints its file, id and the matches the classifier found.

Script cases give the script in `files` and the command that runs it. Script findings name the file and line in their culprit, so check them with `expected_culprits`.
