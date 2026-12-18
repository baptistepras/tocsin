# Tocsin: design specification

> This is the original build brief, kept as the design reference. Amendments agreed after it was written are marked **(amended)** inline; the script inspection addendum is sections 5.9 to 5.11.

You are going to build **Tocsin**, a macOS app that watches every command Claude Code runs on this Mac, logs everything, and alerts me (and blocks when needed) through colored banners. A tocsin is the bell that was rung to warn of danger.

Read this whole brief before doing anything. It records decisions I already made after a long design discussion. Do not reopen them unless something is technically impossible or clearly wrong. In that case, tell me why and propose an alternative.

## 0. How we work together

- **Talk to me in French** in the chat. Write **everything else in American English**: code, comments, docs, commit messages, UI strings in the source (the French UI comes from localization files), `plan.md`. The only French files are `README.fr.md` and the French localization.
- **Do not run `git commit` or `git push` yourself.** You give me the exact commands and I run them.
- **Workflow:**
  1. Read this brief. Check the current Claude Code hooks documentation (https://code.claude.com/docs/en/hooks) because the schema evolves. Do not rely on memory for field names or output formats.
  2. Inspect my environment with read-only commands only: macOS version, `xcode-select -p`, `swift --version`, CPU architecture.
  3. If something in this brief is ambiguous or impossible, ask me now, in one short batch of questions.
  4. Create `plan.md` (see section 11).
  5. Right after the plan, prepare the GitHub repository (see section 12) and give me the commands to run.
  6. Then **wait**. I will tell you when to start each step.
  7. At the end of each step, report in this order:
     - what you did (short);
     - what I must run, if anything (exact commands);
     - what I must check, if anything (concrete things to look at or try);
     - the commit commands for this step (`git add …` and `git commit -m "…"`, with a conventional commit message);
     - whether it is a good moment to push, with the push command if so;
     - what the next step is.
- **Granularity is your call.** You decide whether to build in many small steps or fewer large ones, and when a push makes sense (several pushes or a single one). Choose what keeps the project reliable and easy for me to verify.
- **Code style:**
  - Concise, human-style comments: a few words before a block or at the end of a line. No decorative separators like `// ====` or `# ----`.
  - One or two sentences of doc comment per function, without parameter or return sections.
  - Explicit types in all function signatures.
  - If you write any Python (helper scripts only), use Python 3.12+ with type annotations and the same docstring style.

## 1. Context and goal

I use Claude Code heavily on my Mac, often in several terminals at once: some run Claude Code, others are plain shells, in different project folders. Claude Code runs dozens of commands per prompt. It does show them, but you need ctrl+o to expand them, the output is dense and fast, and in practice I never read it. Sometimes it launches long background processes (for example `caffeinate` for 48 hours).

I want a **semi-automatic mode**: Claude Code runs in auto mode, but I keep control over what matters:
- every command is logged with all useful context;
- risky commands block until I answer Yes or No in a banner;
- less risky ones show a short banner;
- everything is readable in one place, across all terminals and projects.

Hard constraints:
- **Free.** No API calls, no LLM analysis. Classification is purely rule-based.
- **Lightweight.** Near 0% CPU when idle, low RAM, no GPU-heavy effects, no polling loops, nothing that drains the battery.
- **Always on.** It starts at login, survives sleep and wake, and runs autonomously.
- **Private.** No network access at runtime and no telemetry. Logs stay local.
- **Never weaken Claude Code.** For commands that are not red, the hook returns no decision at all, so Claude Code's normal permission behavior applies unchanged.

## 2. Platform and distribution

- macOS first. A native Swift app (SwiftUI with AppKit where needed). Pick the minimum macOS version you need (13+ is fine) and justify it.
- Built with Swift Package Manager and a `Makefile`. No paid Apple Developer account and no App Store. Ad-hoc code signing (`codesign -s -`) for local builds.
- Distribution on a **public GitHub repo**: build from source with a short install guide (`make install`). Unsigned prebuilt releases (with Gatekeeper instructions) and a Homebrew tap may come later. Note them as future work.
- **A Linux and Windows port may come later.** Design for it now:
  - the core (classification, rules, logging, IPC protocol) must have no AppKit or SwiftUI dependency;
  - rules live in JSON data files, not in code;
  - a language-agnostic test corpus (JSON: command, cwd, project root, expected level, expected rule ids) lets a future port in any language reuse the same tests;
  - the IPC protocol is documented (JSON lines over a Unix domain socket on macOS and Linux; a named pipe on Windows later).

## 3. Architecture

Suggested structure (adapt if you have a good reason):

- **`TocsinCore`** (Swift library, platform-neutral): command parsing, classification engine, rules loading, allowlist matching, log writing with file locking, IPC message types.
- **`tocsin-hook`** (small compiled Swift CLI, uses `TocsinCore`): called by Claude Code hooks.
- **`Tocsin.app`** (SwiftUI/AppKit, uses `TocsinCore`): banners, Dock badge, desktop icon, main window, settings, process control.

Why the hook is compiled Swift and not Python: it starts in a few milliseconds, needs no interpreter (macOS only ships an old system Python), and shares exactly the same engine as the app.

### 3.1 Hooks (capture)

- Register hooks in the **user-level** `~/.claude/settings.json`, so they cover every terminal and every project. The installer must **merge** the entries without touching other settings, make a timestamped backup first, and show me what changed. The uninstaller removes only Tocsin's entries.
- Events and matchers:
  - `PreToolUse` on `Bash`: classify, log, and block if red.
  - `PostToolUse` on `Bash`: log completion (exit status, duration, background shell id if any). **(amended)** Also `PostToolUseFailure` on `Bash`, since a failed command fires that event instead and only it carries the exit code. Also `UserPromptSubmit`, `Stop` and `SessionEnd`, used to resolve terminal fallbacks (3.2.8).
  - `PreToolUse` on `Write|Edit|MultiEdit|NotebookEdit`: log to the files journal; red if the path is outside the project (see 5.6) or protected (see 5.4).
  - `PreToolUse` on `Read|Grep|Glob`: only act if the target is a secret (see 5.7). Do not log ordinary reads; that would be too noisy.
  - `PreToolUse` on `WebFetch|WebSearch`: log to the files and web journal, no banner.
- Hook input fields to use (verify against the docs and real payloads): `session_id`, `transcript_path`, `cwd`, `permission_mode`, `hook_event_name`, `tool_name`, `tool_input`. For Bash, `tool_input` contains `command`, `description` and `run_in_background` (the last two may be missing from the docs but are present at runtime). `agent_id` and `agent_type` identify subagents, whose tool calls fire the same hooks.
- **Speed:** for non-red events the hook must return within about 20 to 30 ms. It sends the event to the app fire-and-forget (non-blocking socket write; ignore failures) and never waits for the app.
- **Robustness:** the hook must never crash or hang Claude Code. If anything fails internally, log the error and return `ask` (the safe fallback), not a silent allow.
- **Hook timeout:** set the hook timeout in `settings.json` to a very large value (for example 86400 s) and enforce my blocking timeout inside the hook. Changing the timeout in Tocsin's settings must then not require editing `settings.json`.

### 3.2 Red decision flow

1. The hook classifies the command as red and is not covered by "always allow".
2. It sends the event to the app over the socket and waits for the decision.
3. The app shows a red banner with **Allow / Deny / Always allow…**.
4. Allow: the hook returns `permissionDecision: "allow"`. Deny: it returns `"deny"` with a reason that Claude will see ("Denied by the user in Tocsin").
5. **Timeout** (my setting, default 2 min, 0 = as long as possible): the hook returns `"ask"`, so Claude Code falls back to its own prompt in the terminal. The banner turns grey ("Answer in the terminal"), then goes to the badge and history.
6. **App not running:** same fallback (`"ask"`), and the log records that the app was unreachable.
7. **(amended, verified)** `"ask"` shows the terminal prompt in every permission mode, auto and bypass included (see `docs/hook-behavior.md`), so the fallback stays `"ask"` everywhere. Original text: verify how `"ask"` behaves in Claude Code's auto and bypass permission modes. If it does not prompt me there, the fallback must be `"deny"` with a reason telling Claude to ask me directly in the chat. Document what you found.
8. If I answer in the terminal after a fallback, record the outcome when the matching `PostToolUse` arrives (or record "not executed" otherwise). **(amended)** A refusal in the terminal fires no hook at all. It is detected at the session's next `UserPromptSubmit`, `Stop` or `SessionEnd`, from the transcript.

Several red commands can wait at the same time (parallel tool calls, several terminals). Each has its own banner and its own decision.

### 3.3 Project detection

- Project root = the nearest parent of `cwd` containing `.git`; otherwise `cwd` itself.
- Project name = the root folder's name.

### 3.4 Claude's reason

The details view shows two things:
- the Bash `description` field (short, 5 to 10 words);
- **the last assistant text message before the tool call**, read from the end of `transcript_path` (read backwards from the end of the JSONL file; never load the whole file).

## 4. Levels

| Level | Meaning | Banner | Blocking |
|---|---|---|---|
| 🔴 Red | can irreversibly harm my Mac or projects | stays until I decide or the timeout expires | yes, always |
| 🟠 Orange | a red command covered by "always allow" | default 5 s (configurable), then badge | no |
| 🟡 Yellow | worth knowing (scripts that cannot be read, background jobs, reversible git, etc.) | default 5 s (configurable), then badge | no |
| ⚪ Normal | everything else | none, journal only | no |

### 4.1 Precedence and parsing

1. Order: red > orange > yellow > normal. A command with several reasons takes the highest level. For orange, **every** red reason must be covered by an "always allow" entry; otherwise it stays red.
2. **Compound commands are split** on `&&`, `||`, `;`, `|`, newlines, `$(…)`, backticks, and the inner command of `bash -c`, `sh -c`, `zsh -c`. Each part is classified and the highest level wins.
3. **Transparent prefixes are skipped** and the real command is classified: `sudo` (recorded in the log, but `sudo ping` stays normal), `env VAR=… cmd`, `time`, `nice`, `nohup` (still marks background), `command`, `exec`, `xargs` (classify what xargs runs).
4. **Background** (`run_in_background: true`, `nohup`, trailing `&`, `disown`, `setsid`, `screen -d…`, `tmux new -d`): yellow by default, **red if what runs in background is red**. Exception: `caffeinate` is always red.
5. **Script execution is yellow, never red by itself.** It becomes red only through another rule (another part of the command, background content that is red, etc.).
   **(amended 2026-12-16)** Running a script whose content Tocsin reads (5.9) is normal by itself: only what the script runs gives it a level. A script that cannot be read (missing, too large, binary) stays yellow.
6. Use a real shell tokenizer (quotes, escapes, heredocs, redirections). Do not rely on naive regexes over the raw string. When the command cannot be parsed confidently, fall back to scanning tokens and lean towards the higher level.
7. Every match records the **rule id** and the **culprit token** (for example `rm`, `git push`, `~/.zshrc`) to highlight in the banner.

## 5. Rules

Rules are data in a JSON file with stable ids. There are two kinds:
- **simple rules:** command plus optional subcommand or flag pattern (`rm`, `git push`, `brew install`, `pmset -g`). These are draggable between levels in the settings, and I can add or remove them;
- **smart rules:** conditions that are not a command name (background, outside project, overwrite of an existing file, pipe to a shell, secret read, localhost exception). Each has a level dropdown in the settings and can be disabled, except the tool protection rule (5.4), which is locked to red.

Read-only variants explicitly listed as normal must win over the red rule for the same command (for example `pmset -g` normal, `pmset` red).

### 5.1 Red: deletion and overwrite

- `rm`, `rmdir`, `unlink`, `shred`, `srm`, `truncate`, `find … -delete`, `find … -exec rm`, `xargs rm`, `rsync --delete`, `git clean`.
- **Overwrite of an existing file by the shell**: `>` (not `>>`) to a file that already exists, `tee` without `-a` on an existing file, `mv` or `cp` whose destination exists, `dd`. The hook runs before execution, so it can check whether the target exists. Writing to a new file is not an overwrite. **(amended)** Overwrites inside safe paths (5.6: `/tmp`, `$TMPDIR`, memory and plans) are not flagged, because Claude rewrites its scratch files there all the time.
- This rule targets **shell commands only**. Claude's `Edit`/`Write` tools inside the project stay normal (logged in the files journal), so normal code fixes are never blocked.

### 5.2 Red: git

`git push` (all forms), `git reset` (all forms), `git clean`, `git restore`, `git checkout -- <path>` and `git checkout .`, `git branch -D` / `--delete --force`, `git rebase`, `git stash drop`, `git stash clear`, `git filter-branch`, `git filter-repo`, `git reflog expire`, `git gc --prune`, `git update-ref -d`.

Yellow git: `commit` (including `--amend`), `merge`, `cherry-pick`, `revert`, `switch`, `checkout <branch>`, `stash` (push, pop, apply), `tag`, branch create or rename, `remote add/remove/set-url`, `submodule update`, `apply`.

Normal git: `status`, `log`, `diff`, `show`, `fetch`, `clone`, `pull`, `blame`, branch listing, and everything else not listed above.

### 5.3 Red: downloads, uploads, remote code, packages

- **Downloads and uploads:** `curl`, `wget`, `aria2c`, `scp`, `sftp`, `ftp`, `rsync` with a remote host, `gh release download`, `hf download`, `huggingface-cli download`, `gdown`, `kaggle … download`, `yt-dlp`. **Exception (smart rule):** `curl`/`wget` to `localhost`, `127.0.0.1`, `0.0.0.0` or `[::1]` is normal.
- **Running downloaded code:** `curl … | sh` (or `bash`, `zsh`, `python`), `bash <(curl …)`, `eval "$(curl …)"`, `npx`, `uvx`, `pipx run`, `bunx`.
- **Packages and environments:**
  - `brew` install, uninstall, reinstall, upgrade, update, tap, untap, cleanup, link, unlink, services;
  - `mamba` / `conda` / `micromamba` install, create, remove, uninstall, update, upgrade, `env create/remove/update`, clean, config;
  - `pip`, `pip3`, `python -m pip`, `uv pip`: install, uninstall, download;
  - `uv` add, remove, sync, venv, `python install`, `tool install`; `pipx` install, uninstall; `poetry` add, remove, install, update;
  - `npm` / `yarn` / `pnpm` / `bun`: install, add, remove, uninstall, update, ci;
  - `cargo install`, `gem install`, `go install`, `mas install`, `softwareupdate`.
  - Read-only subcommands (`list`, `show`, `freeze`, `info`, `search`) are normal.

### 5.4 Red: personal config and tool protection

- Writing to `~/.zshrc`, `~/.zprofile`, `~/.zshenv`, `~/.bashrc`, `~/.bash_profile`, `~/.profile`, `~/.gitconfig`, `~/.condarc`, `~/.ssh/`, `~/.config/`; `git config --global`.
- **Tool protection (locked red, never "always allow"-able) (amended):** any write, move or deletion targeting `~/.claude/settings*.json`, `~/.claude/hooks/`, `~/.claude.json`, any project-level `.claude/settings*.json` (a project could set `disableAllHooks`), Tocsin's Application Support folder, the installed `Tocsin.app`, or the `tocsin-hook` binary. Claude must never be able to disable its own watcher.
- **(amended 2026-12-16) Built-in locked rules:** a few more commands get the same treatment as tool protection: red, never "always allow"-able, still blocking with protections off, and impossible to change or switch off from `rules.json`. They live in `Data/locked-rules.json`, compiled in and applied whatever the rules file says, and a normal rule never hides them:
  - **stopping Tocsin:** `kill`, `pkill` or `killall` naming Tocsin, `kill` with Tocsin's process id or group (looked up when the hook runs) or `-1` (every process), `osascript` quitting it, `launchctl` unloading it;
  - **lasting changes to the Mac or its disks:** `diskutil` erase, format or partition commands, `dd` to `/dev/…`, `newfs`/`mkfs`, `rm` of `/`, `~` or a home folder, `csrutil` changes, `tccutil reset`, `nvram` writes and deletions, `security delete-…`;
  - **persistence:** `launchctl load|bootstrap|enable|submit` and installing or editing a crontab.
- Everything else in `~/.claude/` (`CLAUDE.md`, skills, agents, commands, etc.) follows the normal rules: it is outside the project, so red but always-allowable. The memory folders (`~/.claude/projects/*/memory/`) and `~/.claude/plans/` are safe paths (5.6).

### 5.5 Red: macOS system

Red (modifies) versus normal (read-only):

| Red | Normal |
|---|---|
| `caffeinate` (always) | |
| `pmset` (setting) | `pmset -g` |
| `defaults write` / `delete` | `defaults read` |
| `sysctl -w` | `sysctl` (read) |
| `networksetup -set…`, `scutil --set` | `networksetup -get…`, `scutil --get` |
| `osascript` | `osascript -e 'display notification …'` (notification only) |
| `killall Dock` / `Finder` / `SystemUIServer` | `ps`, `top`, `lsof`, `df`, `du` |
| `diskutil` (modifying verbs) | `diskutil list` / `info` |
| `shutdown`, `reboot`, `halt` | `sw_vers`, `system_profiler`, `uname` |
| `screencapture` | `pbpaste` |
| `launchctl` (load, bootstrap, unload, bootout, enable, disable, remove, submit), `crontab`, `at` | `launchctl list` |
| `csrutil`, `spctl`, `tccutil`, `nvram`, `tmutil`, `xattr -d` / `-c`, `security`, `chflags`, `dscl`, `sysadminctl`, `systemsetup` | |

Normal (explicit): `open`, `pbcopy`, `pbpaste`.

### 5.6 Permissions and paths outside the project

- `chmod`, `chown`, `chgrp`: yellow inside the project, red outside.
- **Writing, deleting or moving outside the project root: red.** This covers shell commands (paths found in arguments and redirections) and the `Write`/`Edit` tools (exact `file_path`). Expand `~`, `$HOME`, relative paths and `..` against `cwd` before deciding.
- **Safe paths (editable list, default) (amended):** `/tmp`, `/private/tmp`, `$TMPDIR`, `/dev/null`, `/dev/stdout`, `/dev/stderr`, `~/.claude/projects/*/memory/`, `~/.claude/plans/`. Writes there are not "outside the project". Entries may contain `*` (one path component).
- **Reading outside the project is normal**, except secrets.
- **(amended) Paths are compared after resolving symlinks, on both sides.** Claude Code sends fully resolved paths (`/tmp/x` arrives as `/private/tmp/x`, see `docs/hook-behavior.md`). The project root, the paths found in commands, the safe paths, the protected paths and the secret paths are all resolved before any comparison, including `$TMPDIR` (`/var/folders/…` versus `/private/var/folders/…`). A path that does not exist yet is resolved through its deepest existing parent.
- **(amended)** `NotebookEdit` names its target `notebook_path`, not `file_path`. The outside-project and protection rules read it like `file_path`.
- Paths hidden in variables cannot always be resolved. That is an accepted limitation; document it.

### 5.7 Red: secrets

Secret paths (editable list): `~/.ssh/`, `~/.aws/`, `~/.netrc`, `~/.config/gh/`, `~/.docker/config.json`, `~/.kube/config`, `~/.gnupg/`, `.env` and `.env.*` files (inside the project too), `*.pem`, `*.key`, `*.p12`, `id_rsa*`, `id_ed25519*`, keychain files. Plus the commands `security find-generic-password`, `find-internet-password` and `dump-keychain`.

**(amended)** `Grep` and `Glob` no longer exist in Claude Code, so searches go through the shell. Two levels:

- **Red: a read that explicitly targets a secret.** A command argument or redirection that resolves to a secret path (`cat .env`, `grep x ~/.ssh/config`, `rg token ~/.aws`, `head id_rsa`, `cp ~/.netrc /tmp`), the `Read` tool (or `Grep`/`Glob` where they exist) on a secret path, and the `security` commands above.
- **Yellow, with the note "may read secrets": a recursive search or listing whose root contains a secret path.** For example `grep -r x .`, `rg x ~`, `find ~ -name …`, `ls -R`, `tree`, `fd`. "Contains" means that the root is a parent of a listed secret location (for example `~` contains `~/.ssh/`), or that a file matching a secret pattern sits directly in the root (for example `.env` in `.`). The check is shallow on purpose, to keep the hook fast.
- `rg` (and `fd`) skip hidden and `.gitignore`d files by default, so `rg x .` usually does not read `.env`. Tocsin still flags it yellow, because `--hidden`, `-u`/`-uu`, `--no-ignore` or a ripgrep config file change that.

### 5.8 Yellow

- **Processes:** `kill`, `pkill`, `killall` (except the red `killall` targets above).
- **Files inside the project:** `mv` without overwrite, `sed -i`, `perl -i`, `ln`, `chmod +x`, `patch`.
- **Connections and containers:** `ssh`, `nc`, `docker` run/build/rm/stop (`docker system prune` is red).
- **Script execution (any language).** **(amended 2026-12-16)** The interpreters and launchers below (`script.*` rules) and the task runners whose tasks are read (`make`, `just`, `npm run`, `npm test`, `yarn <script>`) are now normal: their content is inspected (5.9, 5.10) and decides the level. Builds and test tools whose code is not read (`pytest`, `go run`, `cargo run`, `dotnet run`, `swift run`, `tox`) stay yellow.
  - Python: `python`/`python3 file.py`, `python -m …` (pytest included), `python -c "…"`, `ipython`, `jupyter nbconvert --execute`, `papermill`, `torchrun`, `accelerate launch`, `deepspeed`, `uv run`, `mamba run`, `conda run`;
  - Shell: `bash`/`sh`/`zsh script.sh`, `source` or `. script`, `./anything`;
  - Others: `node`, `deno`, `bun run`, `tsx`, `ts-node`, `Rscript`, `julia`, `ruby`, `perl`, `php`, `lua`, `swift file.swift`, `java` / `java -jar`, `go run`, `cargo run`, `dotnet run`;
  - Runners: `make`, `just`, `npm run`, `npm test`, `yarn <script>`, `pytest`.
- **Background jobs** (see 4.1).

### 5.9 Script content inspection

When a command runs a script (python, node, bash, zsh, Rscript, ruby, perl, julia, php, lua, etc., `./file`, `python -c`, `node -e`, and the runners listed in 5.10), the hook reads the script and extracts the commands it executes.

- **Limits:** at most 1 MB per file. Local imports and sourced files are followed one level deep. Above the size cap the file is skipped with the note "too large, not analyzed".
- **(amended 2026-12-16) Limits are settings,** in the `script_inspection` section of `rules.json`, edited on the Rules page: the import depth (default 1, or unlimited) and four budgets per command, 0 meaning unlimited: time (100 ms), total size (16 MB), file count (200) and the size of one file (1 MB). Reading stops at the first budget reached, and the command is yellow, "not fully analyzed". Every file is read at most once per command, so import loops end. **(amended 2026-12-18)** The defaults become an import depth of 2 and 200 ms, which reads any ordinary script up to the 1 MB cap ([performance.md](performance.md)).
- **Shell scripts:** every line is classified with the main engine.
- **Python:** `subprocess.run` / `Popen` / `call` / `check_call` / `check_output`, `os.system`, `os.popen`, `os.exec*`, `os.spawn*`.
- **JavaScript / TypeScript:** `child_process` `exec` / `execSync` / `spawn` / `spawnSync` / `execFile`.
- **Ruby / Perl:** `system`, `exec`, backticks. **R:** `system`, `system2`. **Julia:** ``run(`...`)``.

Levels:

- A script is yellow and never blocking by default. **(amended 2026-12-16)** A script Tocsin reads is normal unless something inside it is yellow or red; one it cannot read is yellow `smart.script-not-analyzed`, a missing one included ("not found, not analyzed"), since the same command may write it first.
- A literal command found in a script that matches a red rule makes the whole command red (blocking). The banner shows the file, the line number and the culprit, for example `train.py:42 rm -rf`.
- Always-allow entries apply to commands found in scripts exactly as to direct commands: a covered red command makes the script orange, not red.
- A command built at runtime (variables, f-strings, concatenation) is yellow with the note "dynamic command, not analyzable". **(amended)** Only when the command name itself is unknown: otherwise the runtime parts are read as unknown values and the literal parts are classified, as `rm -rf "$DIR"` is in a shell. `os.system(f"rm -rf {path}")` is red `fs.rm`; `os.system(cmd)` is yellow.
- **(amended)** Files above the size cap and binary files use the smart rule `smart.script-not-analyzed` (yellow), with the notes "too large, not analyzed" and "binary, not analyzable".
- Native file operations (`shutil.rmtree`, `os.remove`, `fs.rm`, `unlink`, ...) form a separate smart rule: yellow with a note, **disabled by default**.

### 5.10 Language coverage

- Per-language patterns live in a JSON data file (like the rules), so a new language is a data entry, not new code.
- Shipped languages: shell (sh, bash, zsh), Python, JavaScript/TypeScript, Ruby, Perl, PHP, Lua, R, Julia, Swift, Go, Rust, Java/Kotlin, C/C++, PowerShell.
- **Jupyter notebooks** (`.ipynb` run through `papermill`, `jupyter nbconvert --execute` or `jupyter execute`): parse the JSON, scan the code cells, and treat `!cmd` lines and `%%bash` / `%%sh` / `%%script` cells as shell commands.
- **Task runners:** Makefile targets (`make <target>`), `package.json` scripts (`npm` / `yarn` / `pnpm` / `bun run`), `justfile` recipes. Their recipes are shell commands, classified with the main engine.
- **Generic fallback for unknown languages:** scan string literals for commands matching red rules and report them as yellow with the note "possible command" (non-blocking, lower confidence).
- **Compiled binaries** (no readable source): yellow note "binary, not analyzable".

### 5.11 Script inspection budget and tests

- Target under 10 ms for typical scripts; the hook budget for non-red events (13) still applies.
- The corpus (14) gets cases for every language, notebooks, runners, dynamic commands, the generic fallback, the size cap and always-allow on script findings.
- The README documents the limits: static analysis only; dynamic and obfuscated code cannot be fully analyzed.

## 6. "Always allow"

- The red banner has an **Always allow…** button. Clicking it asks for the scope:
  1. this exact command, in this project (**default selection**, the most prudent);
  2. this rule (for example every `git push`), in this project;
  3. this rule, everywhere.
- Commands covered this way become **orange**: non-blocking banner with a **Revoke** button.
- **Revoke** applies from now on. It cannot undo what already ran. If the process is still running, the Stop process button (section 8) is there for that.
- Settings list every entry: command or rule, scope, project, creation date, number of times used, and a Revoke button. **(amended 2026-12-16)** This list is the main window's Always allowed page.
- The tool protection rule (5.4) can never be always-allowed. The button is hidden for it.
- **(amended)** An exact-command entry remembers the red reasons (rule and culprit) it was granted for. If the same command later shows a new red reason, for example a script that gained an `rm -rf` on another line, it is red again. A rule-scope choice on a command with several red rules adds one entry per rule.

## 7. Banners (UX)

### 7.1 Compact banner

- Color strip or background by level, project name, the command on one line (truncated) with the **culprit token highlighted**.
- Buttons depending on the case:
  - **Details** (always);
  - red: **Allow**, **Deny**, **Always allow…**;
  - orange: **Revoke**;
  - **Stop process**, when the process is still running (yellow, orange, and red after approval);
  - **×** to close.
- Banners are **non-activating panels**: they never steal keyboard focus from my terminal.
  **(amended 2026-12-16)** The command, its details and Claude's messages can be selected and copied with ⌘C. A banner takes the keyboard only when I click inside that text, never on its own and never for its buttons.
- **(amended 2026-12-16)** Allowing a call with a locked rule (tool protection and the built-in locked rules, 5.4) asks first: Allow shows a warning for each kind of rule matched, with **Cancel** and **Allow anyway**. Deny answers at once. The warnings: tool protection can switch Tocsin off unseen; stopping Tocsin leaves nothing watched until it is reopened; lasting changes may not be undoable; persistence runs things later, outside Claude Code and outside Tocsin's watch.
- Hovering a banner pauses its timer.

### 7.2 Details view

A larger panel (expanding the banner or as a sheet) with: full command, matched rules and culprit tokens, Claude's `description`, Claude's last message before the call (3.4), cwd, project, session, subagent if any, timestamp, background flag. A red banner keeps its Allow / Deny / Always allow buttons inside the details view.

### 7.3 Queue

- Banners stack in the chosen corner. At most N are visible (setting, default 4; **(amended)** default 3). Below them, a counter shows "+3 pending".
- **No banner is ever skipped.** A banner's timer starts when it becomes **visible**, not when it arrives.
- Red banners always sit at the top of the stack.
- The stack grows downward when banners are at the top of the screen, and upward when they are at the bottom.

### 7.4 Timers

- Yellow display duration: default 5 s. Orange: default 5 s. **0 = stays until I close it.**
- Red: a single setting, the **blocking timeout**, default 120 s. **0 = as long as possible** (in practice capped by the hook timeout, 24 h). The red banner lives exactly as long as the block (3.2).
- **Seen versus unseen:** a banner I close is seen. A banner that expires by itself is unseen and increments the badge. Opening the history marks items as seen.

### 7.5 Stop process

- The hook does not get a PID. The app finds the process by matching the command line among descendants of the `claude` processes. If several identical processes match, the app asks me which one.
- On click: send SIGTERM, wait about 3 s, check again.
- Show the result as a **small message under the banner** (not a new banner, which would disturb the queue): **Stopped**, **Already finished**, or **Failed: still running** with a **Force** button (SIGKILL). If the banner is already gone (click from history), show the result in the history row.
- Process scanning happens **only on demand** (click, or while the Running processes view is open, refreshing every few seconds only while it is visible).
- **(amended 2026-12-16)** To hide Stop once a process has ended, the app looks for a call's process once: when the call goes to the background, or 2 s after it starts if it has not finished (a short command costs nothing). It then asks the kernel to report the exit (a process source), so nothing polls and the Running view needs no refresh. Stop goes away when the process ends, and the call leaves the Running view.

## 8. Presence: Dock, desktop, menu bar

- **Dock icon** with a badge: number of unseen alerts. Clicking it opens the main window.
- **Desktop icon:** a small borderless window at desktop icon level, showing the Tocsin icon and the same badge. The badge color matches the highest unseen level. Draggable; its position is remembered. Clicking it opens the main window.
- **Menu bar icon:** optional, **off by default**.
- Each of the three can be toggled in the settings.

## 9. Main window

Tabs or sidebar:
1. **History:** all events, filters by level, project, session and date, plus text search. Each row expands into the details view. Export to CSV or Markdown.
   **(amended 2026-12-16)** A sidebar holds the pages, in this order: General (the window opens on it), History, Running, Files and web, Always allowed; Rules and the full settings come later. The history reads the newest month first and older months on request. The search keeps calls where every word appears (any case, any accent) in the command or target, description, project, folder, rule ids or culprits. Exports hold what the filters keep, oldest first; a CSV cell starting with `=`, `+`, `-` or `@` gets a leading `'`, so a spreadsheet never runs a command's text as a formula.
2. **Running processes:** background processes launched by Claude that are still alive, with Stop process.
   **(amended 2026-12-16)** Besides the calls heard since launch, it lists the other shells Claude Code runs (started before Tocsin, or not matched to a call), scanned every 3 seconds only while the page is on screen.
3. **Files and web:** the files and web journal.
4. **Always allowed:** the list from section 6.
5. **Rules:** see 10.3.
6. **Settings:** see section 10.

## 10. Settings

- **(amended 2026-12-16)** The settings are pages of the main window, which opens on General: General (10.1), Banners (10.2) and Logs (10.4) close the sidebar, after the Rules page (10.3), which also holds the script inspection limits (5.9). Settings… (⌘,) opens General. The sound for red banners is on the Banners page. Launch at login comes with onboarding (plan 8.1).

### 10.1 General

- **Language: English and French from the start.** On first launch, a screen asks which language to use. It can be changed later. **(amended)** Use classic `Localizable.strings` files (`en.lproj`, `fr.lproj`): a String Catalog needs `xcstringstool`, which ships only with Xcode, and the project must build with the Command Line Tools alone.
- Launch at login (`SMAppService`), on by default after onboarding.
- Dock icon, desktop icon, menu bar icon toggles.
- Optional sound for red banners, off by default.
- **(amended 2026-12-16) Protections off**, off by default: red calls no longer block. They get a banner as long as a yellow one ("Not blocked"), keep their color, and are logged with the decision source `protections-off`; Claude Code's own permissions decide. Tool protection and the built-in locked rules (5.4) still block, so Tocsin cannot be removed or stopped, nor the Mac changed for good, without asking.

### 10.2 Banners

- Durations (7.4) and red blocking timeout.
- Max visible banners.
- **Position:** quick presets (four corners, top center, bottom center) and a **Place** button. Place shows a real ghost banner on screen that I drag where I want, then confirm.
- Screen choice when several displays are connected. Read the screen sizes from macOS (`NSScreen`); never ask me to type a resolution.
- **Width and height** with fields or sliders and a live preview.
- **Color per level** (red, orange, yellow) with the macOS color picker.

### 10.3 Rules

- Three columns: **Red**, **Yellow**, **Normal** (explicit overrides only, since normal is the default for everything unlisted).
- Simple rules are chips that I can **drag between columns**, add manually or delete.
- Smart rules are listed with a level dropdown and an enable toggle. Tool protection is shown locked, and so are the built-in locked rules, read-only.
- Editable lists: safe paths (5.6) and secret paths (5.7).
- A "Test a command" field: I type a command and a cwd and see the level, matched rules and culprit tokens. Very useful for tuning.
- Reset to defaults.
- **(amended 2026-12-16)** The rules editor is the Rules page of the main window. Changes stay in a draft until Save, so "Test a command" can try them first; it also takes optional script content, read in place of the file the command runs, and shows orange when "always allow" covers the call. Secret exceptions are edited with the secret paths. Reset to defaults asks first, and a damaged `rules.json` is never written over.

### 10.4 Logs

- Location (read-only display, with an Open in Finder button), retention (default 6 months), export.
- **(amended 2026-12-18)** Retention and compression are a whole number (1 to 120) and a unit (hours, days, weeks, months). Compression is off by default; when on, it must surely come before deletion (a month as 28 to 31 days), else the settings refuse it and a hand-edited pair turns it off. Maintenance runs at launch and on wake, with no timer.

## 11. Storage and logs

- Everything lives in `~/Library/Application Support/Tocsin/`: `rules.json`, `allowlist.json`, `settings.json`, `logs/`, the socket, and `bin/tocsin-hook`.
- The hook reads `rules.json`, `allowlist.json` and `settings.json` directly on each call, so it works even when the app is closed. The app writes these files atomically (write to a temp file, then rename).
- **Journals (JSONL, append-only, with `flock` because several hooks can write at once):**
  - `all.jsonl`: every command event;
  - `red.jsonl`, `orange.jsonl`, `yellow.jsonl`: one journal per color;
  - `files-web.jsonl`: `Write`/`Edit`/`MultiEdit`/`NotebookEdit` and `WebFetch`/`WebSearch` events. A red file event (outside the project, protected) also goes to `red.jsonl`.
  - Monthly rotation (for example `logs/2026-12/…`). **(amended 2026-12-18)** Daily files: one folder per day inside its month (`logs/2026-12/2026-12-18/…`), so a retention in hours or days can delete whole days. Decision and post events are written compact (their own fields, `ref`, tool, level, `tool_use_id`); readers join them to the pre event.
- **Fields per entry:** `id` (UUID), `timestamp` (ISO 8601 with time zone), `event` (pre, post, decision), `session_id`, `agent_id` / `agent_type` if any, `project_name`, `project_root`, `cwd`, `tool_name`, `command` or `file_path` / `url`, `description`, `run_in_background`, `sudo` flag, `level`, `rules` (ids and culprit tokens), `decision` and `decision_source` (user, always-allow, timeout-fallback, app-unreachable, terminal), `exit_code` and `duration_ms` (post), `transcript_path`. Decision and post events reference the pre event's `id`.
- **(amended)** The color journals take every event of their level from any tool, so an orange or yellow file event goes to `orange.jsonl` or `yellow.jsonl` as a red one goes to `red.jsonl`. Entries also carry `tool_use_id`, `prompt_id`, `permission_mode`, `query` (WebSearch), `allowed_by`, `wait_ms`, `interrupted`, the background task id and output path, rule notes and `issues`. The decision `not-executed` and the source `hook-error` are added. The pre event's `id` is derived from `session_id` and `tool_use_id`, so the later hook processes can reference it. The full format is in `docs/log-format.md`.

## 12. Install, uninstall, onboarding

- `make build`, `make app` (assemble the `.app` bundle from SPM output, ad-hoc sign it), `make install` (copy the app to `~/Applications`, copy the hook binary, merge the hooks into `~/.claude/settings.json` with a backup and a printed diff), `make uninstall` (remove only Tocsin's hook entries; optionally keep logs), `make test`.
- First launch: language choice, then a short onboarding explaining what Tocsin does. It offers to install the hooks if `make install` did not, and asks about launch at login.
- If the hooks are missing or modified (for example after a Claude Code update rewrote the settings), the app shows a warning and a Repair button.
- **(amended)** `make uninstall` is complete: hook entries first, then the launch-at-login registration, the app, the hook binary and Application Support (logs kept with `KEEP_LOGS=1`).
- **(amended) Emergency exit.** The PreToolUse hooks use `onFailure: "block"`, so a broken or missing hook binary would block every Bash command. A documented way out works from a normal terminal without the hook binary: `tocsin-hook uninstall-hooks`, the standalone `tocsin-unhook` script (no dependency on the binary), or removing the entries by hand. `make install` only registers a binary that passed its self-test, and uninstalling removes the hook entries before any file.
- **(amended 2026-12-18) Hook health.** The app watches Claude Code's settings file and its bin folder with kernel file events (no polling). Missing or changed entries give an orange warning with Install or Repair; entries that point to a missing or failing binary (self-tested at launch and after each change) give a red warning with Repair and Remove the hooks. The warning tops every page of the main window, and the window opens when the hooks stop working.
- **(amended 2026-12-18) Onboarding and uninstall in the app.** The welcome screen has four steps: language, what the levels mean, the hooks, and opening at login (on by default). It marks onboarding done only at its last step, so closing it early shows it again at the next launch. `Tocsin.app` carries the hook binary and `tocsin-unhook`, so its Install and Repair buttons (welcome screen and General page) work without `make install`, with the same order: copy, self-test, then register. Opened at login, the app starts without its main window. The General page also holds the hooks' state, Open at login, and Uninstall Tocsin…, which follows `make uninstall`'s order, can keep the journals, removes the app's preferences too, and quits. `make uninstall` runs `Tocsin --uninstall-cleanup` to unregister the login item, which only the app can do.

## 13. Performance budget

- Idle: about 0% CPU, target under 60 MB of RAM, no timers running while nothing happens.
- Hook: under about 30 ms for non-red events.
- No blur or heavy animation effects. Simple, fast transitions.
- Event-driven everywhere (socket, file events). Process scanning only on demand.

## 14. Tests

- A large JSON test corpus for the classifier (section 2): every rule in section 5, compound commands, prefixes, quoting, heredocs, redirections, overwrite with an existing and a new target, outside-project paths with `~`, `..` and relative paths, safe paths, secrets, background cases (yellow, red inside background, `caffeinate`), localhost exception, read-only variants, always-allow scopes, and the locked tool protection.
- Tests for the settings merge and unmerge (do not break an existing `settings.json`).
- Tests for log writing under concurrency.
- A manual test checklist in the docs for the UI (queue, timers, placement, stop process, timeout fallback, app closed).

## 15. plan.md

Create `plan.md` at the repo root:
- numbered phases and steps: `1.1`, `1.2`, …, `2.1`, `2.2`, …;
- for each step: goal, files touched, what "done" means, and how I can verify it;
- a final section "Future work": Linux and Windows ports, unsigned prebuilt releases with Gatekeeper instructions, a Homebrew tap, and anything else you identify.

You may restructure the plan later if you learn something, but tell me when you do.

**(amended 2026-12-18)** With phase 8 done, the plan moved to `docs/plan.md`.

## 16. GitHub repository (right after the plan)

Prepare everything for a **public** repository, then give me the commands to run:
- Repository name: `tocsin`.
- A short description, for example: "Watch, log and gate the shell commands Claude Code runs on your Mac." (You may propose a better one.)
- Topics: for example `claude-code`, `macos`, `swift`, `swiftui`, `developer-tools`, `security`, `hooks`, `ai-agents`, `command-monitoring`.
- `README.md` (English) and `README.fr.md` (French), linked to each other: what it is, why, screenshots placeholder, install from source, uninstall, how the levels work, privacy (no network, local logs), limitations (it sees the command, not what a script does internally; paths in variables; rules are heuristics), roadmap. Describe the license as **source-available, free for noncommercial use**, not "open source".
- `LICENSE`: the full text of **PolyForm Noncommercial License 1.0.0**, with the line `Required Notice: Copyright (c) 2026 Baptiste Pras (https://github.com/baptistepras)`.
- `CONTRIBUTING.md`: how to contribute, code style (section 0), how to run tests, and this clause: "By contributing, you agree that the author may also distribute your contribution under other licenses, including commercial ones."
- `.gitignore` for Swift, SPM, Xcode and macOS (`.build/`, `DerivedData/`, `*.xcuserstate`, `.DS_Store`, etc.).
- Move this brief into `docs/SPEC.md` as the design reference.
- Commands for me: `git init`, first commit, `gh repo create tocsin --public --description "…" --source . --remote origin`, `gh repo edit --add-topic …`, and the first push.

## 17. Known limitations to document

- Tocsin sees the command text, not what a script does internally (`python script.py` that deletes files is only yellow).
- Paths built in variables or computed at runtime may not be resolved. **(amended)** `cd` is followed through a command line (`cd /tmp && rm x` reads `/tmp/x`), but it is not scoped to subshells, and after `cd "$DIR"` relative paths are unknown. A symlink created earlier in the same command line is not seen. **(amended)** A quoted `~` is literal text, as in the shell. An unquoted `~` right after `name=` (`dd of=~/x`) is read as the home folder, as bash does even though zsh does not.
- Rules are heuristics and will need tuning over the first days; the "Test a command" field and the editable rules exist for that.
- Only Claude Code's tool calls are seen, not commands I type in my own terminals.
- **(amended)** Stop process finds what still runs below Claude Code. A process the command detached from its shell (`nohup x &`, `setsid`, a daemon) is no longer below Claude Code once the shell ends, so it is not found: "Already finished".
- Script inspection (5.9 to 5.11) is static analysis only. It sees literal commands; commands built at runtime, obfuscated code, code beyond the import depth or past a budget (two levels, 200 ms and 1 MB by default, see 5.9), compiled binaries and native file operations (unless their rule is enabled) are not fully analyzed.
