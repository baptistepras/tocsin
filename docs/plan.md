# Tocsin: build plan

The design reference is [docs/SPEC.md](SPEC.md). This plan says in which order it gets built and how each step is checked. Section numbers like "SPEC 5.4" point into that file.

## Environment and decisions

### Build environment (checked on 2026-12-08)

- macOS 27.0.1, Apple M5 (arm64).
- Command Line Tools only (`/Library/Developer/CommandLineTools`), no Xcode.
- Swift 6.2.4, macOS SDK 26.2.
- Claude Code 2.1.337. `~/.claude/settings.json` has no `hooks` key yet.
- `gh` 2.106.1, Python 3.12.

### Consequences of building with the Command Line Tools only

- **Tests use Swift Testing** (`import Testing`). The CLT ship `Testing.framework` but not `XCTest`. Two workarounds, found in step 1.1: the `Makefile` passes the CLT framework path to `swift test`, and test files get Foundation through `@testable import TocsinTestSupport`, because the CLT lack the `_Testing_Foundation` module that a direct `import Foundation` would load.
- **Localization uses `Localizable.strings`** (`en.lproj`, `fr.lproj`) instead of a String Catalog, which needs Xcode's `xcstringstool` (SPEC 10.1, amended).
- **No asset catalog.** The app icon is an `.icns` built with `iconutil` from PNGs, and the bundle is assembled by the `Makefile`.
- **No Instruments.** The performance check (7.3) uses `ps`, `top`, `footprint` and a small timing harness.

### Minimum macOS version: 14 (Sonoma)

- The Observation framework (`@Observable`) needs macOS 14. It keeps SwiftUI state simple and cheap: views only update when what they read changes, which helps the idle budget.
- `SMAppService` (launch at login) and `MenuBarExtra` need macOS 13, so 14 covers them.
- Going lower would mean `ObservableObject` everywhere. Going higher would gain nothing we need.

### What the current hooks documentation changes (code.claude.com/docs/en/hooks, read on 2026-12-08)

Step 1.2 then checked all of this against real sessions. The verified facts are in [docs/hook-behavior.md](hook-behavior.md), and the points below are updated accordingly.

- **Exec form.** Hooks are registered with `command` set to the absolute binary path and `"args": ["hook"]`, which runs the binary with no shell. The path contains a space (`Application Support`), and exec form avoids quoting problems.
- **`onFailure: "block"`** (Claude Code 2.1.295+) goes on the PreToolUse entries. Without it, a crashed or timed-out hook lets the tool call through. With it, a crash or timeout blocks the call. The hook still answers `ask` itself for every error it can catch (SPEC 3.1); `onFailure` is only the safety net for a crash.
- **The other edge of `onFailure: "block"`.** If the hook binary is broken or missing (a bad build, the app or Application Support deleted), **every** Bash command in every project gets blocked, and Claude cannot repair it, because its own commands are blocked too. Tocsin therefore has an emergency exit that works from a normal terminal without the hook binary, and safeguards that keep a broken binary from being registered (see "Emergency exit" below and steps 1.2, 5.2 and 8.2).

### Emergency exit (when Claude Code blocks every command)

Three ways out, from the most convenient to the most basic. All of them run in a normal terminal, outside Claude Code. They are documented in both READMEs, in a section reachable from the top of the page.

1. `tocsin-hook uninstall-hooks`: needs the hook binary to work.
2. `tocsin-unhook`: a standalone script that does **not** use the hook binary. It is plain `sh` with an embedded JavaScript for Automation snippet (`/usr/bin/osascript -l JavaScript`, present on every Mac) that removes Tocsin's entries from `~/.claude/settings.json`, after a backup. It is installed next to the hook (`~/Library/Application Support/Tocsin/bin/tocsin-unhook`) and also lives in the repository (`scripts/tocsin-unhook`), so it is available even if Application Support is gone.
3. By hand: open `~/.claude/settings.json` in any editor and delete the hook entries whose `command` contains `tocsin-hook`, or add `"disableAllHooks": true` at the top level as a temporary switch.

Safeguards against getting there:

- `make install` copies the binary under a temporary name, then renames it, so a half-copied binary never sits at the registered path. It runs `tocsin-hook self-test` from the installed path, and only merges the hooks if that succeeds.
- Uninstalling (by `make uninstall` or from the app) removes the hook entries **before** deleting any file.
- The app checks that the binary exists and runs whenever the hooks are installed, and warns otherwise (8.2).
- **Verified in 1.2:** a missing binary does block every Bash call, and `tocsin-unhook` unblocks the **running** session without a restart (settings are reloaded live). `onFailure: "block"` therefore stays.
- **`timeout`** is in seconds and has no documented maximum. We set 86400, as planned. Step 1.2 confirmed it is accepted, and step 5.1 that a hook running **longer than 600 s** is still waited for (660 s tried).
- **Correlation uses `tool_use_id`.** It is present in PreToolUse, PostToolUse and PostToolUseFailure, so a post event finds its pre event without guessing. The pre event's log `id` is derived from `session_id` + `tool_use_id`, so the post hook can reference it without shared state.
- **Exit status.** The Bash `tool_response` holds `stdout`, `stderr`, `interrupted` and `isImage`, with no exit code. A failed command fires **PostToolUseFailure** instead of PostToolUse, with `error` starting with `Exit code N` and `is_interrupt`. Tocsin therefore also registers `PostToolUseFailure` on `Bash`. `duration_ms` comes with the input. (Verified in 1.2.)
- **Background tasks (verified in 1.2).** `PostToolUse` fires at **launch**, with `tool_response.backgroundTaskId` and `backgroundOutputPath`. No hook fires when the task ends, so its exit status is unknown to Tocsin. It is logged as started, and shown as running until a process scan says otherwise.
- **`MultiEdit`, `Grep` and `Glob` do not exist** in Claude Code 2.1.337, and `WebFetch` only runs inside the `web-fetch` subagent (verified in 1.2). They stay in the matchers because it costs nothing and covers other versions, but secret detection relies mainly on `Read` and shell commands.
- **Paths arrive resolved** (verified in 1.2): launched from `/tmp/…`, Claude Code reports `/private/tmp/…`. Every path comparison resolves symlinks on both sides.
- **`ask` and permission modes (verified in 1.2).** A hook `ask` shows the terminal prompt in **all six modes**: `default`, `acceptEdits`, `plan`, `auto`, `bypassPermissions` and `dontAsk` (the docs suggested `dontAsk` would auto-deny). The fallback is therefore `ask` in every mode, with no mode-dependent `deny`.
- **A `deny` blocks in every mode**, including `bypassPermissions`, and an `allow` never overrides the deny or ask rules from your settings. Blocking red commands therefore always works.
- **Project settings can disable hooks** (`disableAllHooks`). This is why project-level `.claude/settings*.json` files are under the locked tool protection (SPEC 5.4, amended).
- **"Not executed" after a terminal fallback** (SPEC 3.2.8, revised after 1.2). Refusing in the terminal interrupts the whole turn, and **no hook fires at all**, not even `Stop`. The refusal only appears in the transcript, as a `tool_result` marked `User rejected tool use`. Tocsin therefore registers cheap `UserPromptSubmit`, `Stop` and `SessionEnd` hooks. When one of them arrives for a session with a fallback that never got a PostToolUse(Failure), Tocsin looks up that `tool_use_id` in the transcript tail and records "rejected in the terminal" or "not executed".

### Default data is compiled in

`rules.json`, `script-patterns.json` and the default settings live under `Data/` in the repo, which is their single source of truth. A small build step embeds them into `TocsinCore`. The hook therefore works even if Application Support is missing or damaged, and the app can "Reset to defaults" without looking for a resource bundle.

## Repository layout (target)

```
Package.swift
Makefile
Data/                      default rules, script patterns, settings (JSON)
Sources/TocsinCore/        platform-neutral engine (Foundation only)
Sources/tocsin-hook/       the hook CLI
Sources/Tocsin/            the macOS app (SwiftUI + AppKit)
Tests/TocsinCoreTests/     Swift Testing suites
Tests/corpus/              language-agnostic JSON test corpus
Tests/fixtures/            real hook payloads, sample scripts and notebooks
docs/                      SPEC, IPC protocol, rules format, hook behavior, manual tests
scripts/                   helper scripts (data embedding, hook probe, unhook, icon, benchmarks)
```

## Phase 0: repository

### 0.1 Repository and plan

- **Goal:** a public repository ready for the first push.
- **Files:** `plan.md`, `docs/SPEC.md` (the brief, moved and amended), `README.md`, `README.fr.md`, `LICENSE`, `CONTRIBUTING.md`, `.gitignore`.
- **Done:** files are written, and you have the `git` and `gh` commands.
- **Verify:** read `plan.md` and the two READMEs, then check the repository page on GitHub after the push.

## Phase 1: skeleton and ground truth

### 1.1 Swift package and Makefile skeleton

**Status:** done.

- **Goal:** the three targets compile, and tests run, with the Command Line Tools alone.
- **Files:** `Package.swift`, `Makefile` (`build`, `test`, `clean`), stubs in `Sources/*`, one trivial test.
- **Done:** `make build` and `make test` succeed from a clean checkout.
- **Verify:** run `make build && make test`.

### 1.2 Probe real hook payloads and `ask` behavior

**Status:** done. Findings in [docs/hook-behavior.md](hook-behavior.md). Two checks are deferred: a hook waiting more than 600 s (step 5.1), and the shape of a `background_tasks` entry in `Stop` (it will appear in the real logs).

- **Goal:** replace assumptions with facts before the engine depends on them.
- **How:** `tocsin-hook --capture <dir>` writes each raw stdin payload to a file and answers according to a `PROBE_*` marker in the Bash command (`allow`, `ask`, `deny`, crash, exit 1, sleep). It is registered **only in a throwaway test project's** `.claude/settings.local.json`, never in your user settings. You run a short scripted session in that project in each permission mode (`default`, `acceptEdits`, `plan`, `auto`, `bypassPermissions`, `dontAsk`). `scripts/hook-probe.sh` sets it up, so the probe can be repeated after a Claude Code update.
- **Files:** `Sources/tocsin-hook/Capture.swift`, `scripts/hook-probe.sh`, `scripts/tocsin-unhook` (first version), `docs/hook-behavior.md`, `Tests/fixtures/payloads/*.json` (anonymized).
- **Done:** `docs/hook-behavior.md` records the real fields for Bash (`description`, `run_in_background`, where the background task id appears), PostToolUse and PostToolUseFailure, Write, Edit, NotebookEdit, Read, Grep, Glob, WebFetch and WebSearch, `agent_id` for subagents, and what `ask` does in each mode. It also confirms that `timeout: 86400` is accepted, that `onFailure: "block"` blocks on a crash, what happens when the hook binary is **missing** with `onFailure: "block"`, and whether editing settings reloads hooks live (so that the emergency exit takes effect without restarting Claude Code). A rough `scripts/tocsin-unhook` is tried on the throwaway project to prove the way out works. The fallback table (`ask` or `deny`, per mode) is settled.
- **Verify:** you follow the checklist I give you (about 10 minutes), then read `docs/hook-behavior.md`.

## Phase 2: classification engine (TocsinCore)

### 2.1 Shell tokenizer and splitter

**Status:** done. Compound commands (groups, `if`, loops, `case`, functions) are flattened into simple commands, each with its pipeline position, background flag and substitution flag. Nesting is capped (12 substitution levels, 32 recursion levels shared across them) so parsing stays within a 512 KB thread stack. Prefixes such as `sudo` are left to the classifier (2.3), which calls `ShellParser.embeddedScript(in:)` after stripping them.

- **Goal:** turn a command string into simple commands, with words, redirections and structure.
- **Scope:** quotes, escapes, `$'…'`, heredocs (with `<<-` and quoted delimiters), redirections (`>`, `>>`, `>|`, `&>`, `2>`, `<`), splitting on `&&`, `||`, `;`, `|`, `&` and newlines, `$(…)`, backticks, `<(…)`, subshells, braces, the inner script of `bash -c`, `sh -c` and `zsh -c`. When parsing fails, a best-effort token scan with a `lowConfidence` flag.
- **Files:** `Sources/TocsinCore/Shell/*.swift`, `Tests/TocsinCoreTests/ShellParserTests.swift`.
- **Done:** parser tests pass, including malformed input (no crash, never an infinite loop).
- **Verify:** `make test`.

### 2.2 Rules format and default rules

**Status:** done. `Data/rules.json` has 176 simple rules and 13 smart rules. `scripts/embed-data.sh` (run by `make build` and `make test`) generates `Sources/TocsinCore/Generated/EmbeddedData.swift`, which is committed, and a test fails if it drifts from `Data/`. Read-only variants win through one general rule: when a normal simple rule matches a command, it wins over the other simple rules for that command. Rules load in two modes. `full` (the app, before saving) also reports unknown keys and invalid regular expressions. `fast` (the hook) skips those two checks. Loading the defaults takes about 3 ms in release and matching takes about 20 µs per command. Regular expressions are compiled only when tested, because the first one costs 2 ms of ICU loading. Moved to 2.3: transparent prefixes and the arguments each command writes. They will extend the `commands` table in `rules.json`, designed together with the code that uses them.

- **Goal:** all of SPEC 5.1 to 5.8 as data.
- **Content:** simple rules (command, subcommand, flag patterns, level, read-only overrides that win over the red rule of the same command), smart rules (background, outside project, overwrite, pipe to shell, secret read (red), secret search (yellow, "may read secrets"), localhost exception, tool protection locked to red, native file operations disabled by default), safe paths (with `*` components), secret paths and protected paths. Stable ids such as `git.push` and `smart.overwrite`.
- **Files:** `Data/rules.json`, `Sources/TocsinCore/Rules/*.swift`, `docs/rules-format.md`, the embed build step.
- **Done:** the rules load and validate (unique ids, known levels, no locked rule set lower than red), and the format is documented.
- **Verify:** `make test`, then skim `docs/rules-format.md`.

### 2.3 Classifier

**Status:** done. `Classifier.classify(_:context:)` takes a `ToolCall`, built straight from a hook payload's `tool_name` and `tool_input`, and returns the level, the matches (rule id, culprit, note, locked flag), the journal, the project, `usesSudo` and `runsInBackground`. The file system is injected (`FileSystemProbe`): `LocalFileSystem` for the hook, and `VirtualFileSystem` described in data for the tests and the corpus. Symlink resolution is shared between the two. Command knowledge is data, in the `commands` table of `rules.json`: prefixes, written and overwritten arguments, search roots, `find -exec`, `python -m`. Choices made: overwrites in safe paths are not flagged (SPEC 5.1 amended); a secret is read only if it exists, and the name entries (`.env`) only match files, so a `.env/` virtualenv is not a secret; deleting or moving a parent of a protected location (`rm -rf ~/.claude`) is tool protection; `cd` is followed through the line. Speed in release on the real disk: about 5 to 8 ms to load and 1 to 4 ms to classify.

- **Goal:** command plus context in, level and matches (rule id, culprit token, note) out.
- **Scope:** transparent prefixes (`sudo` recorded, `env`, `time`, `nice`, `nohup`, `command`, `exec`, `xargs`), background detection (red if what runs in the background is red, `caffeinate` always red), project root detection, path resolution (`~`, `$HOME`, `$TMPDIR`, relative paths, `..`, then **symlinks resolved on both sides** of every comparison, through the deepest existing parent for paths that do not exist yet, see SPEC 5.6), outside-project writes, safe paths, overwrite detection through an injectable file-system probe, secrets (red for an explicit secret target, yellow "may read secrets" for a recursive search or listing whose root contains one, SPEC 5.7), the localhost exception, tool protection, file events for `Write`/`Edit`/`NotebookEdit` (which uses `notebook_path`)/`Read`/`Grep`/`Glob`, web events for `WebFetch` (`url`) and `WebSearch` (`query`), which are normal and go to the files and web journal, and level precedence.
- **Files:** `Sources/TocsinCore/Classifier/*.swift`, `Sources/TocsinCore/Project.swift`.
- **Done:** every example in SPEC 4 and 5.1 to 5.8 gives the expected result in unit tests.
- **Verify:** `make test`.

### 2.4 Always-allow and the orange level

**Status:** done. `Allowlist.apply(to:subject:)` turns a red call orange only when every red match is covered, and lists the entries used in `Classification.allowedBy`. Locked matches are never covered. `allow(_:subject:scope:)` refuses calls with a locked match. For the rule scopes it adds one entry per red rule not yet covered. Exact-command entries (keyed by `ToolCall.subject`) remember the red reasons they were granted for, so a new reason (a script that gained an `rm`) makes the command red again. When several entries cover a match, the most specific one gets the use. Entries carry use counts and their last use, and the file is JSON with snake_case keys and ISO 8601 dates. Storing the file under Application Support comes in 4.1.

- **Goal:** the three scopes (exact command in project, rule in project, rule everywhere), orange only if **every** red reason is covered, tool protection never coverable, use counts.
- **Files:** `Sources/TocsinCore/Allowlist/*.swift`.
- **Done:** tests cover partial coverage (stays red), full coverage (orange), and scope mismatches.
- **Verify:** `make test`.

### 2.5 Language-agnostic test corpus

**Status:** done. 597 cases in 8 files (`Tests/corpus/README.md` documents the format). Each file has a `defaults` block (cwd, env, `fs` as a list of paths where a trailing `/` marks a folder, symlinks) that its cases can override or extend, and cases may also give `unexpected_rules`, `expected_sudo` and `expected_journal`. Every default simple rule is named by at least one case. `smart.possible-command` and `smart.native-file-operations` wait for phase 3. The corpus found two bugs, now fixed: a quoted `~` was expanded (`touch '~/x'` creates `./~/x`), and `${TMPDIR}x` lost the trailing slash macOS puts in `$TMPDIR`. An unquoted `~` right after `name=` (`dd of=~/x`) is read as the home folder, as bash does (zsh does not), which is the cautious reading.

- **Goal:** the large JSON corpus of SPEC 14, and a Swift runner for it.
- **Format:** `{ "id", "command" | "tool", "cwd", "project_root", "fs": {existing files}, "symlinks": {link: target}, "env": {"HOME", "TMPDIR"}, "allowlist": […], "expected_level", "expected_rules": […] }`, with the file-system state described in data so that another port can replay it.
- **Files:** `Tests/corpus/*.json`, `Tests/corpus/README.md`, `Tests/TocsinCoreTests/CorpusTests.swift`.
- **Done:** a few hundred cases covering every rule, compound commands, prefixes, quoting, heredocs, redirections, overwrite of new and existing targets, `~`, `..` and relative paths, safe paths (memory and plans included), both spellings of resolved paths (`/tmp` and `/private/tmp`, `/var/folders` and `/private/var/folders` for `$TMPDIR`, on the payload side and on the list side), `NotebookEdit` through `notebook_path`, secrets (explicit targets in red, such as `cat .env`, `grep x ~/.ssh/config`, `rg token ~/.aws`, `head id_rsa` and the `Read` tool; recursive searches and listings in yellow, such as `grep -r x .`, `rg x ~` and `find ~ -name …`; and the same searches in roots that hold no secret, which stay normal), background cases, localhost, read-only variants, always-allow scopes and locked tool protection. All pass.
- **Verify:** `make test` prints the number of corpus cases.

## Phase 3: script content inspection (SPEC 5.9 to 5.11)

### 3.1 Inspection framework and language patterns

**Status:** done. `docs/script-inspection.md` documents the behavior and the patterns format. The 16 language entries (shell plus 15) are read by one generic scanner and call extractor; no language has its own Swift code. Runtime values inside a command are kept as `$DYNAMIC`, so `os.system(f"rm -rf {path}")` is red and only an unknown command name is yellow "dynamic" (SPEC 5.9, amended). Size cap and binaries use the new yellow smart rule `smart.script-not-analyzed`. Shell command lines now carry their line number. New script rules: `script.kotlin`, `script.kotlinc-script`, `script.rust-script`, `script.tcc-run`, and more names for Python, Node, Lua, Java and PowerShell. Timing, measured for 3.3: a 300-line Python script takes about 4 ms, but a 300-line shell script about 45 ms, all of it in the existing engine (about 45 µs per command, the same as the source typed directly). That cost is what 3.3 must bring down.

- **Goal:** find the script behind a command, read it within the limits, and turn what it executes into findings for the main engine.
- **Scope:** detecting the script (`python file.py`, `node x.js`, `bash x.sh`, `./file`, `source`, `Rscript`, `ruby`, `perl`, `julia`, `php`, `lua`, `swift file.swift`, `go run`, `java`, `pwsh`, …) and inline code (`python -c`, `node -e`, `perl -e`, `ruby -e`). 1 MB cap ("too large, not analyzed"). Local imports and sourced files followed one level deep. Literal arguments become command strings (list forms such as `["rm", "-rf", x]` are rebuilt), and non-literal calls give "dynamic command, not analyzable". Findings carry file and line (`train.py:42 rm -rf`). Binary files give "binary, not analyzable".
- **Patterns as data:** `Data/script-patterns.json`, with one entry per language: file extensions, shebang names, interpreter names, call patterns (function names, argument shape: string, list, template), import or source syntax, comment and string syntax, native file operations. The first set covers shell, Python, JavaScript/TypeScript, Ruby, Perl, PHP, Lua, R, Julia, Swift, Go, Rust, Java/Kotlin, C/C++ and PowerShell.
- **Files:** `Sources/TocsinCore/Scripts/*.swift`, `Data/script-patterns.json`, `docs/script-inspection.md`.
- **Done:** each language finds a literal red command, flags a dynamic one, and ignores comments. Always-allow applies to findings (red becomes orange).
- **Verify:** `make test`.

### 3.2 Notebooks, task runners, generic fallback

**Status:** done. `docs/script-inspection.md` documents notebooks, task runners, the generic reader and native file operations. Everything that matches commands is data in `Data/script-patterns.json` (`task_runners`, `script_rules`, the `notebook` and `generic` languages); reading Makefiles, justfiles and package.json is Swift (`Makefile.swift`, `Justfile.swift`, `Runners.swift`, `Notebook.swift`, `Fallback.swift`). Beyond the plan: commands matched by a `script.*` rule get their file argument read (`torchrun train.py`), `%pip` magics are classified as `pip`, make's `$(shell …)` becomes a command substitution, and justfile backticks and `#!` recipes are inspected. Makefile variable expansion has a budget, so a hostile makefile cannot hang the hook. To measure in 3.3: every command now also asks whether it is a task runner and, when no script is found, whether a `script.*` rule matched it. Also for 3.3: the call extractor looks for each call's closing bracket from the call, so a file full of unclosed calls costs time quadratic in its size; a timeout there is safe (the hook blocks and asks), but a bound would be better.

- **Goal:** the rest of SPEC 5.10.
- **Scope:** `.ipynb` run by `papermill`, `jupyter nbconvert --execute` or `jupyter execute` (code cells, `!cmd` lines, `%%bash`/`%%sh`/`%%script` cells). `make <target>` (with its prerequisite targets, one level of included makefiles), `npm`/`yarn`/`pnpm`/`bun run <script>` (with `pre`/`post` scripts), `just <recipe>`. A generic string-literal scan for unknown languages ("possible command", yellow). The native file operations smart rule (disabled by default).
- **Files:** `Sources/TocsinCore/Scripts/{Notebook,Runners,Fallback}.swift`, fixtures in `Tests/fixtures/scripts/`.
- **Done:** tests pass for each case.
- **Verify:** `make test`.

### 3.3 Corpus and budget for scripts

**Status:** done. Three corpus files (`scripts-languages.json`, `scripts-runners.json`, `scripts-limits.json`, 92 cases) cover every language, notebooks, runners, dynamic commands, the generic reader, the size cap, binaries and always-allow. The corpus format gains `files` (contents, or a text repeated for large files) and `expected_culprits` (rule and culprit pairs, for file and line). `make bench` runs `scripts/bench_inspect.py` on the release `tocsin-bench` tool (not shipped): typical scripts of about 300 lines take 1 to 7 ms; the 300-line shell script went from about 24 ms to 5 to 7 ms. For phase 5: the hook is a new process per call, so it also pays the first classification, which loads the script patterns (about 3 ms, on top of about 3 ms for the rules); measure it in the real hook against the 30 ms budget. The gains came from a disk cache per classification, a name index for interpreters and task runners, bracket matching in one pass in the call extractor (linear time on unclosed calls), and byte comparisons in paths, globs and command names (Swift string comparisons with `contains("/")` or `split` cost up to a microsecond each). Files just under the 1 MB cap take 0.2 to 1.3 s, linear in their size; the bench checks them against 2 s. `docs/script-inspection.md` has a Performance section.

- **Goal:** the corpus cases of SPEC 5.11, and the timing target.
- **Scope:** corpus entries for every language, notebooks, runners, dynamic commands, the fallback, the size cap and always-allow on script findings (the corpus format gains a `files` map with script contents). A benchmark over typical scripts.
- **Files:** `Tests/corpus/scripts-*.json`, `Tests/fixtures/scripts/`, `scripts/bench_inspect.py`.
- **Done:** all pass, and the benchmark shows under 10 ms for typical scripts (a few hundred lines) in a release build.
- **Verify:** `make test`, then `make bench`.

## Phase 4: storage, logs, IPC

### 4.1 Paths, settings, atomic files

**Status:** done. `docs/storage.md` describes the folder, the read and write rules and every `settings.json` key. The default settings are `Data/settings.json`, embedded like the rules. `StorageLayout` gives every path (`logs/2026-12`, the socket, `bin/`); `AtomicFile` writes through a temporary file, `fsync` and `rename`, folders `0700` and files `0600`; `TocsinFiles` loads settings, allowlist and rules for the hook and saves them for the app. Reading never fails: missing or damaged files give the defaults (an empty allowlist, so allowed commands turn red again rather than the reverse), with an issue to report, and the damaged file is kept. Settings are read key by key: a bad value keeps its default, numbers are clamped, the rest of the file applies. A rules file is checked in full before it is written. Not done here: which process creates the folder (the app at launch, `make install`), and showing load issues, both for phases 5 to 7.

- **Goal:** the Application Support layout (SPEC 11), the `settings.json` model with defaults, and atomic writes (temp file, then rename).
- **Files:** `Sources/TocsinCore/Storage/*.swift`.
- **Done:** missing or corrupt files fall back to defaults without crashing, and tests cover it.
- **Verify:** `make test`.

### 4.2 Journals

**Status:** done. `docs/log-format.md` describes the files and every key; SPEC 11 is amended (color journals take every tool, the added keys, `not-executed`, `hook-error`). `JournalEntry` builds pre, decision and post events from a `ToolCall`, a `Classification` and an `EventContext` (the payload fields). The pre event's id is a UUID derived from `session_id` and `tool_use_id`, so later hook processes can set `ref` without reading the journal. `JournalStore` routes each entry (`all` or `files-web`, plus its color), appends it under `flock` with a 2 s lock timeout, starts a new line after a line cut short, reads journals back (skipping bad lines) and prunes months past the retention. The test runs 20 processes × 200 lines through `tocsin-stress`, a small executable that is not shipped, plus 8 threads × 100 lines. Pruning is called by the app in phase 7.

- **Goal:** append-only JSONL journals with `flock`, monthly folders (`logs/2026-12/`), and the fields of SPEC 11 (plus `tool_use_id`, `prompt_id`, `permission_mode`, background task id and output path, script findings and notes).
- **Files:** `Sources/TocsinCore/Log/*.swift`, `docs/log-format.md`.
- **Done:** a concurrency test with 20 processes × 200 lines gives no torn or lost line.
- **Verify:** `make test`.

### 4.3 IPC protocol

**Status:** done. `docs/ipc-protocol.md` describes the framing, every message and both sides. `IPCMessage` is versioned (`v: 1`); another version, an unknown type or a bad body reads as `unknown` and is answered with `error`. `IPCClient.send` is fire-and-forget within 20 ms (non-blocking connect and write, no SIGPIPE); `IPCClient.request` waits for the answer within the given timeout and tells `unreachable` from `timedOut`, which the hook maps to `app-unreachable` and `timeout-fallback`. `IPCServer` runs on one GCD queue: it answers `hello`, `ping` and unreadable messages itself, keeps each `decision_request` connection for the app to answer from any thread, reports connections closed before an answer, replaces a stale socket, refuses to start next to a live server, and removes the socket on stop. Tests cover the round trip, 16 concurrent red calls, no server (with and without a stale socket file), a busy server (events still return at once) and a stuck one (a 4 MB event gives up at its budget, a request times out). The JSON coding is shared with the journals (`JSONLines`).

- **Goal:** JSON lines over a Unix domain socket (`~/Library/Application Support/Tocsin/tocsin.sock`): `event` (fire-and-forget), `decision_request` and `decision` (red), and `hello` and `ping` (health). Versioned messages.
- **Scope:** a non-blocking client for the hook (connect, then write with a short send timeout, ignoring failures) and a GCD-based server, both in `TocsinCore` with no AppKit.
- **Files:** `Sources/TocsinCore/IPC/*.swift`, `docs/ipc-protocol.md`.
- **Done:** a round-trip test, a test with no server (the hook returns immediately), and a test with a slow server (the hook does not wait for non-red events).
- **Verify:** `make test`.

### 4.4 Transcript tail reader

- **Goal:** the last assistant text message before the tool call (SPEC 3.4), read backwards in chunks from the end of the JSONL file, with a cap on how much is read.
- **Files:** `Sources/TocsinCore/Transcript.swift`, fixtures.
- **Done:** tests with a large file show bounded reads, and the result is correct when the last entries are tool calls.
- **Verify:** `make test`.

**Status:** done. `TranscriptReader` reads the transcript backwards in 64 KB chunks, within 16 MB from the end, and skips lines over 4 MB without keeping them. Only lines that can matter are decoded: a byte search for the `tool_use_id`, `"assistant"` or `"user"` comes first. `lastAssistantText(before:)` finds the call, then the nearest earlier assistant text (blocks joined by a blank line, text in the call's own line included); a user prompt or interruption ends the search, so text from an earlier turn is never shown as the reason. `outcome(of:)` reads the call's `tool_result`: succeeded, failed, rejected in the terminal, blocked by a hook, no result yet, or not found; the hook uses it in phase 5 to resolve terminal fallbacks (SPEC 3.2.8). Both report the bytes read and whether the budget cut the search short. The fixture `Tests/fixtures/transcripts/session.jsonl` is anonymized and keeps the line shapes of real transcripts. Tests cover every chunk size down to 1 byte, a 20 MB file (a recent call costs one 64 KB read; an early one stops at the budget), a 5 MB line, a last line cut short, and blank text blocks.

## Phase 5: the hook, end to end

### 5.1 tocsin-hook

- **Goal:** the real hook: read stdin, classify, log, notify the app, and answer.
- **Behavior:** non-red gives no output and exit 0, after a fire-and-forget notification. Red, not covered: send `decision_request`, wait up to the blocking timeout read from `settings.json`, then answer `allow`, `deny` ("Denied by the user in Tocsin") or the fallback `ask` (the same in every mode, see 1.2). App unreachable gives the fallback, logged as `app-unreachable`. Any internal error is logged and answered with `ask`. `Write`/`Edit`/`MultiEdit`/`NotebookEdit` go to the files and web journal (and to `red.jsonl` when red). `WebFetch` and `WebSearch` are logged there too, with no banner. `Read`/`Grep`/`Glob` are logged only when they hit a secret. PostToolUse and PostToolUseFailure log completion (exit code parsed from the `Exit code N` line, background task id and output path). `UserPromptSubmit`, `Stop` and `SessionEnd` close pending terminal fallbacks through the transcript lookup described above. All paths are compared after resolving symlinks.
- **Files:** `Sources/tocsin-hook/*.swift`.
- **Done:** integration tests feed the captured payloads from 1.2 (every tool, `WebFetch` and `WebSearch` included) into the built binary and check its stdout, exit code and journal lines. Timing for non-red events is under 30 ms (p95, release build). A red command left waiting for more than 10 minutes is still answered (the long-timeout check deferred from 1.2).
- **Verify:** `make test`, then `make bench`.

**Status:** done. `docs/hook.md` describes the hook event by event. PreToolUse classifies, applies "always allow" to red calls, journals and sends the entry to the app; a red call waits for the app's `decision` within the blocking timeout read from `settings.json`, then answers `allow`, `deny` ("Denied by the user in Tocsin") or `ask` (`timeout-fallback`, `app-unreachable`, or `hook-error` for a payload the hook cannot use). Damaged files fall back to the defaults with an issue in the entry. After an `ask`, the call waits in `pending/`: its PostToolUse settles it as allowed in the terminal; otherwise `UserPromptSubmit`, `Stop` or `SessionEnd` read the transcript (refused gives `deny`, no result at the end of a turn gives `not-executed`). Subagent calls are read from the subagent's own transcript, found in this step. Post events take the pre event's level, found at the end of the journal (`JournalStore.findEntry`). `--root` points the hook at another folder, for tests and the benchmark. 12 integration tests run the built binary on every captured payload, with a stand-in app for red calls (allow, deny, silent, absent). `make bench` also times the release hook: p95 7 to 17 ms on non-red events. Claude Code waits for a hook running longer than 600 s: a 660 s probe call ran to completion (`docs/hook-behavior.md`).

### 5.2 Settings merge, install, uninstall

- **Goal:** add Tocsin's entries to `~/.claude/settings.json` and remove them without touching anything else.
- **Scope:** the merge logic lives in `TocsinCore` so that the app's Repair button reuses it. It makes a timestamped backup, prints a diff, is idempotent, and recognizes its own entries by the hook path. `tocsin-hook install-hooks`, `uninstall-hooks`, `check-hooks` and `self-test` subcommands. The standalone `scripts/tocsin-unhook` (see "Emergency exit"), installed next to the hook. Makefile targets `install` (atomic copy, self-test, then merge) and `uninstall` (hook entries first, then files; hook only at this stage, completed in 8.1) with `KEEP_LOGS=1`. The emergency exit section of both READMEs.
- **Files:** `Sources/TocsinCore/Install/*.swift`, `scripts/tocsin-unhook`, `Makefile`, `README.md`, `README.fr.md`, tests on sample settings files (yours included, anonymized: `model`, `autoMode`, `modelSettings`…).
- **Done:** merge-then-unmerge gives back the original JSON, other hooks are untouched, and invalid JSON is refused without writing anything. `tocsin-unhook` gives the same result as `uninstall-hooks`, and is tested on the same sample files.
- **Verify:** **before** `make install`, read the emergency exit section and keep it at hand. Then run `make install`, look at the printed diff and the backup, and check `/hooks` in Claude Code. Finally, a drill: run `tocsin-unhook` in a normal terminal, check that the entries are gone, and run `make install` again.
- **Status:** done. `JSONValue` parses and writes JSON keeping key order and numbers as written, in the format Claude Code and `JSON.stringify(…, null, 2)` use, so an install followed by an uninstall gives back the original file byte for byte. Entries go after the user's own groups; a reinstall replaces older Tocsin entries and changes nothing when they are current. The file's permissions are kept and a symlinked settings file is changed where it points. `$CLAUDE_CONFIG_DIR` is honored. `make uninstall` stops before deleting any file if the entries are still there. Known edge: an event list that was empty before the install disappears at uninstall.
- **Milestone:** from here, Tocsin already works without the app. Every command is logged, and red commands fall back to Claude Code's own prompt. It is a good point to use it for a day and tune the rules.

## Phase 6: the app, core experience

### 6.1 App bundle and lifecycle

- **Goal:** `make app` builds `Tocsin.app` (Info.plist, `.icns`, `en`/`fr` `Localizable.strings`, ad-hoc signature), and `make install` copies it to `~/Applications`.
- **Scope:** single instance, Dock icon toggle (activation policy), an in-app language override that takes effect without a restart, and no timers when idle.
- **Files:** `Sources/Tocsin/App/*.swift`, `Resources/`, `scripts/make_icon.py`, `Makefile`.
- **Done:** the app launches from `~/Applications`, and `codesign -dv` shows an ad-hoc signature.
- **Verify:** open the app, then switch the language.
- **Status:** done. AppKit runs the app (`NSApplicationDelegate`, menus built in code) and SwiftUI draws the window content, so the Dock icon, windows and later the banners stay under control. The bundle starts with `LSUIElement` and switches to a Dock icon at launch when the setting is on, so turning it off shows nothing at all. One app per Tocsin folder, through a `flock` on `app.lock`; a second copy asks the first to show its window. Opening the app again (Finder, Spotlight, Dock) shows the window, even without a Dock icon. Strings are looked up by the app itself (`StringsTable`), so the language changes live, menus included; AppKit's own texts follow at the next launch. The app quits cleanly on SIGTERM, which `make install` uses to replace a running copy. The icon is drawn by `scripts/make_icon.py` and committed. Extended attributes are stripped before signing and when copying to `~/Applications`, because iCloud Drive's Finder flags on `~/Documents` break a strict signature check. Measured: 31 MB of memory and 0 % CPU when idle (`top`).

### 6.2 Socket server, event store, badge

- **Goal:** receive events and decision requests, keep recent events in memory (bounded) and load history from the journals on demand. Unseen count on the Dock badge.
- **Files:** `Sources/Tocsin/Model/*.swift`.
- **Done:** running commands in Claude Code updates the badge.
- **Verify:** run a yellow command in Claude Code and watch the badge.
- **Status:** done. `CallLog` (in `TocsinCore`) joins each call's pre event, latest decision and post event by the pre event's id, keeps the last 1,000 calls, and rebuilds a month of calls from `all.jsonl` and `files-web.jsonl` for the history. The app starts the socket at launch and removes it on quit. A red, orange or yellow pre event counts as unseen on the Dock badge, unless the main window is the key window; bringing it to the front marks everything seen. Until then, the main window lists the last 100 calls under its settings. Red calls: until the banners exist (6.3), the app answers each `decision_request` with an error, so the hook hands the call to the terminal at once (in 35 ms) instead of waiting out the blocking timeout with nothing on screen. The hook says so in its reason ("the Tocsin app could not ask you: …"). Unseen alerts are not kept across a restart.

### 6.3 Banners and queue

- **Goal:** SPEC 7.1, 7.3 and 7.4: non-activating `NSPanel`s, colors by level, the culprit highlighted (the file:line culprit for script findings), the buttons for each level, a stack in the chosen corner, red always on top, N visible with "+3 pending", timers that start when a banner becomes visible and pause on hover, seen and unseen, and the grey "Answer in the terminal" state at timeout.
- **Files:** `Sources/Tocsin/Banners/*.swift`.
- **Done:** red decisions reach the hook, and parallel red commands get independent banners.
- **Verify:** the banner section of `docs/manual-tests.md`.
- **Status:** done. The queue, its timers and the layout are in `TocsinCore` (`BannerQueue`, `BannerLayout`, `BannerText`) and tested with simulated time. Waiting red calls come first, then the rest by arrival. A yellow, orange or grey banner's time only runs while it is visible and not hovered; a red call's deadline is the hook's own (the request's `timeout_ms`). A red call whose hook goes away turns grey: "Answer in the terminal" at the deadline, "No longer waiting" before it (Claude Code interrupted). A grey banner stays as long as a yellow one, at least 5 s. Closing a waiting red banner with × sends `error` to the hook, so the terminal asks at once. A banner that goes away by itself counts on the badge; one closed or answered does not. Each banner is its own non-activating panel that cannot become key, so typing stays in the terminal; it takes the first click, and tracks the pointer even while another app is active. One timer, set for the next deadline, and none when no banner is on screen. Details expands the banner with the full command, rules, Claude's description and folder, until 6.4 brings the details view. The banner looks like a macOS notification: a rounded card, an icon tile in the level's color, capsule buttons, and a close button under the pointer; a debug build draws samples with `--snapshot-banners`. At most 3 banners show by default (the SPEC said 4). Always allow, Revoke and Stop process come in 6.4 and 6.5.

### 6.4 Details view and Always allow

- **Goal:** SPEC 7.2 (all fields, script findings with file and line) and SPEC 6 (the scope sheet with the prudent default, revoke, Always allow hidden for tool protection).
- **Files:** `Sources/Tocsin/Banners/Details*.swift`, `Sources/Tocsin/Allowlist/*.swift`.
- **Done:** an always-allowed command comes back orange with Revoke.
- **Verify:** the manual checklist.
- **Status:** done. Details opens inside the banner: the full command with a copy button, each rule with a dot of its level, its culprit (`train.py:42 rm -rf` for a script finding) and note, Claude's description, Claude's last message (read from the transcript off the main thread, once per banner; a subagent's own transcript for its calls), project, folder, session, subagent, time, background, sudo and permission mode. "Always allow…" shows the three scopes inside the red banner, the exact command selected; confirming writes `allowlist.json` (read again first; a damaged file is never written over and the banner says so), then allows the call with `allowed_by` naming the entries. It is hidden for tool protection and for calls with no project. An orange banner has Revoke, which removes the entries that allowed it, and counts a use of them when it appears. The core rebuilds the call from the journaled entry (`JournalEntry.call`, `redMatches`, `canAlwaysAllow`, `Allowlist.allow(_ entry:)`), so the app compares exactly what the hook compares.
- **Changed with it (2026-12-16):** running a script is no longer yellow by itself. The `script.*` rules are normal, so only what the script runs gives it a level; these rules never hide another rule on the same command, as normal rules otherwise do (`perl -i` stays yellow). A script that does not exist yet, such as one the same command writes first, is yellow `smart.script-not-analyzed`, "not found, not analyzed". The task runners whose tasks are read are normal too (`run.make`, `run.just`, `run.npm-script`, `run.yarn-script`, listed in `runner_rules`); a missing Makefile or justfile is yellow, not analyzed. Builds and test tools whose code is not read (`pytest`, `go run`, `cargo run`, `dotnet run`, `swift run`, `tox`) stay yellow.

### 6.5 Stop process

- **Goal:** SPEC 7.5: find matching descendants of `claude` processes on demand (`proc_listallpids` + `KERN_PROCARGS2`), ask which one if several match, SIGTERM, check after 3 s, Force (SIGKILL), and show the result under the banner or in the history row.
- **Files:** `Sources/Tocsin/Processes/*.swift` (process scanning isolated behind a protocol for a later port).
- **Done:** Stop works on a `sleep 600` started in the background by Claude.
- **Verify:** the manual checklist.
- **Status:** done. Claude Code runs a Bash call as `zsh -c '… eval '<command>' …'`, leading a process group of its own (observed on 2026-12-16), so the shell is the process to stop. `ProcessFinder` (core, tested) matches that `eval` form, with `'` escaped either way, among the descendants of the `claude` processes (or Node running its CLI), keeps the outermost match, and signals the shell, what it started (deepest first) and its group when no Claude Code process shares it. A process counts as still alive only with the same PID, arguments and start time. `DarwinProcessScanner` reads this user's processes with `proc_listallpids` and `proc_pidinfo`, and the arguments (`KERN_PROCARGS2`) only of Claude Code and what runs below it: about 2 ms for 580 processes. The table is read only on a click. Stop shows on yellow and orange banners of a Bash call not finished yet or sent to the background, and on the same calls in the main window's recent list (for a red call allowed earlier, whose banner is gone). Several matches give a list by PID and start time. The result shows under the banner or the row: Stopped, Already finished, Failed: still running with Force (SIGKILL, checked again after 1 s). The banner holds still while a stop is under way or waits for a choice. Checked on real processes: a background `sleep` stopped by SIGTERM, and one ignoring SIGTERM stopped by Force.
- **Then (2026-12-16):** `ProcessTracker` finds a call's process once (when it goes to the background, or 2 s after it starts if still running), then watches its exit with a kernel process source. Stop shows only while the process runs, and Stop uses the tracked process directly, so identical commands no longer need a choice. The main window has two views: Recent commands, and Running, the calls whose process still runs (SPEC 9.2, early).
- **Copy and expand (2026-12-16):** the command in a banner and in its details, Claude's description and last message are `NSTextView`s that select and copy with ⌘C and ⌘A. A banner panel becomes key only when such text is clicked (`becomesKeyOnlyIfNeeded`), never for its buttons, so typing stays in the terminal. In the main window, a click on a row opens the same details view, where everything can be selected. Claude's messages are loaded once per call for both (`ClaudeMessages`).

### 6.5b Protections off (added 2026-12-16)

- **Goal:** a setting, off by default, for running fully automatic: red calls no longer block, and get a banner like a yellow one with the same logs and colors.
- **Status:** done. `protections_off` in `settings.json`, a toggle with a warning in the main window (moving to the settings window in 7.4). The hook reads it for red calls only; with it on, a red call is logged with a decision `allow` from `protections-off`, sent to the app as an event, and answered with nothing, so Claude Code's own permissions decide. Tool protection still waits for an answer, so the hooks cannot be removed without asking. The banner says "Not blocked", and the history row too.

### 6.6 Desktop icon and menu bar

- **Goal:** SPEC 8: a desktop-level borderless window with a badge colored by the highest unseen level, draggable with its position remembered, an optional menu bar icon (off by default), and the three toggles.
- **Files:** `Sources/Tocsin/Presence/*.swift`.
- **Verify:** the manual checklist.
- **Status:** done. The desktop icon is a borderless window one level above the desktop icons (so it takes clicks) and below every other window, on every Space. It shows the app icon, "Tocsin" and the unseen badge, whose color is the highest unseen level (`EventStore.highestUnseen`). A click opens the main window; past 3 points of movement it is a drag, and the place is saved in `desktop_icon_position` (back to the top right corner if that place is on no screen any more). The menu bar icon, off by default, is a bell with the unseen count in the same color, and a menu to open Tocsin or quit. The Dock, desktop and menu bar toggles are in the main window until the settings window (7.4). Nothing polls: the badges follow the unseen alerts.
- **Locked rules and warnings (added 2026-12-16):** Allow on a red banner whose rules include a locked one first shows a warning per kind (`JournalEntry.protectionWarnings`), with Cancel and Allow anyway. Only banners can allow a waiting call, so the app needs nothing more. Besides tool protection, `Data/locked-rules.json` adds built-in locked simple rules, applied whatever `rules.json` says: stopping Tocsin, lasting changes to the Mac or its disks, and persistence (SPEC 5.4). `kill` with a process id is checked against the running Tocsin through libproc (`ProcessProbe`, `LocalProcesses`; the corpus uses `tocsin_processes`), as is a negative group id, and `kill -1` is locked too. Corpus `Tests/corpus/locked.json`.

## Phase 7: main window and settings

### 7.1 History

- **Goal:** filters (level, project, session, date), text search, rows that expand into details, CSV and Markdown export. Journals are read lazily, month by month.
- **Verify:** filter and export on real data.
- **Status:** done. The main window has a sidebar: General (the settings so far, until 7.4, and the page the window opens on), History and Running (the list that was on the main page; 7.2 completes it). `HistoryStore` reads the newest month when the history opens and one more month per "Load …" click, off the main thread, and joins it with the calls heard live (a call split across two months is joined back). Filters and export live in TocsinCore (`HistoryFilter`, `HistoryExport`, tested): levels as chips, project, session (named by project, start time and id), date (today, 7 days, 30 days, between two dates), and a search where every word must appear, in any case and accent, in the command or target, description, project, folder, rule ids and culprits. Export writes what the filters keep, oldest first, with localized column names; CSV cells that a spreadsheet would run as a formula start with `'`. Stop is offered only for calls heard since launch that may still run, never for denied ones or calls read from the journals. `Tocsin --snapshot-main <file.png>` draws the window in a debug build.

### 7.2 Running processes, Files and web, Always allowed

- **Goal:** SPEC 9 tabs 2 to 4. The process list refreshes every few seconds **only while visible**.
- **Verify:** the manual checklist, and CPU drops back to 0 when the tab closes.
- **Status:** done. The sidebar reads General (where the window opens), History, Running, Files and web, Always allowed. Running lists the calls the tracker follows, then "Other processes from Claude Code": the shells below Claude Code that no call heard since launch owns (`ProcessFinder.claudeShells`, which reads the command back from `eval '…'`), with start time, PID, Stop, and the details of the newest call with the same command. That scan runs every 3 s only while the Running page shows and the window is visible on screen (occlusion state); otherwise nothing runs. Files and web is the history limited to calls without a command, with the same filters and export. Always allowed lists the entries (command or rule, scope and project, reasons, creation, uses) with Revoke, and reads `allowlist.json` again after each change.

### 7.3 Rules editor

- **Goal:** SPEC 10.3: Red, Yellow and Normal columns with draggable chips, add and delete, the built-in locked rules shown read-only (they are not in `rules.json`), smart rules with level dropdowns and toggles (tool protection locked, script inspection and native file operations included), editable safe and secret paths, "Test a command" (command, cwd, and optional script content), reset to defaults.
- **Verify:** move `git push` to yellow, then test it in the field and in Claude Code.
- **Status:** done. A Rules page closes the sidebar. Changes go to a draft (`RuleDraft`, in TocsinCore and tested) and reach `rules.json` only with Save, after the full check; Discard changes goes back to the saved rules. The hook reads the file on its next call. Simple rules are chips in Red, Yellow and Normal columns, dragged between columns, filtered by pattern, id or description, and clicked for their details (pattern, argument conditions, a level picker and Delete). A column's + adds a rule from a pattern, checked at once, and an optional description; its id is `custom.` plus the pattern's words. The built-in locked rules close the Red column, read-only. Smart rules have a switch and a level; tool protection shows locked. Safe paths, secret paths and their exceptions are edited as chips, each new entry checked. "Test a command" classifies a command in a folder (by default the last call's) with the draft, as the hook would, orange included, and shows each rule with its culprit and note; optional script content stands for the file the command runs (`CommandTest.scriptPath` offers it: `train.py`, the Makefile…), through a file system with that one file replaced. The result follows each change of the draft. Reset to defaults deletes `rules.json` after a confirmation. A damaged `rules.json` is shown and never written over. In French, the built-in rules' descriptions come from `Resources/fr.lproj/Rules.strings` (a test checks it covers every rule); a description changed by hand shows as written.
- **Known limit (to decide in phase 8):** a saved `rules.json` is a full copy of the rules, so rules added to the defaults by a later Tocsin version do not reach it. The locked rules are not affected (they are never in the file).

### 7.4 Settings

- **Goal:** SPEC 10.1, 10.2 and 10.4: general settings, banners (durations, blocking timeout, max visible, position presets, the Place ghost banner, screen choice from `NSScreen`, size with live preview, colors per level), sound, and logs (location, retention, export).
- **Script inspection settings (decided 2026-12-16):** these become settings, stored where the hook already reads on every call (`rules.json`, with compiled-in defaults), shown with their cost and measured at their largest values (SPEC 13: under 10 ms for typical scripts):
  - **import depth:** how many levels of local imports and sourced files are followed. Default 1, with an "unlimited" choice;
  - **time budget** per command. Default 100 ms;
  - **total size budget** per command: bytes read across all files. Default 16 MB;
  - **file count budget** per command. Default 200 files;
  - **size cap of one file** (today the fixed `max_file_bytes`, 1 MB, about 25,000 to 30,000 lines of Python). Default 1 MB.
  - **0 means unlimited** for each budget. Reading stops at the first budget reached. Installed packages (site-packages, `node_modules`, the standard library) are never read.
- **How the budgets apply:** a file above the one-file cap is skipped with yellow `smart.script-not-analyzed`, "too large, not analyzed", as today. Past any of the three per-command budgets, reading stops and the call is yellow `smart.script-not-analyzed`, "not fully analyzed", never silently normal. The clock is checked between files and every few thousand tokens inside a file, which costs nothing measurable. With a time budget the same command may be read in full on an idle Mac and not on a busy one; the worst case is one more yellow alert. The engine takes the clock as a parameter, so tests use a fake clock and stay reproducible.
- **Import loops (decided 2026-12-16):** every file is read at most once per command (one set of files already read, shared by imports, sourced files and scripts that run scripts), so a loop (`a.py` imports `b.py`, which imports `a.py`) ends at once and reading always ends, even with every budget at 0 and no depth limit.
- **Warnings:** with the time budget at 0, the settings say a command may wait as long as reading takes; with the one-file cap at 0, that a huge file is loaded whole into memory.
- **Tests:** a two-file loop, a three-file loop, a file imported from several places, each budget reached (the time budget with the fake clock), 0 as unlimited for each, and the depth setting at 0, 1, 2 and unlimited.
- **Verify:** the manual checklist.
- **Status:** done. The settings are pages of the main window: General (language, Dock, desktop and menu bar icons, protections off) stays first, and Banners and Logs close the sidebar under a line; Tocsin > Settings… (⌘,) opens General. Banners: yellow and orange durations, the red blocking timeout, the red sound with a Play button, how many show at once, the six presets, Place… (a real sample banner with a dashed outline, dragged anywhere, even to another screen, then Done saves a custom position on the screen it was left on; `BannerLayout.customOrigin` is the inverse of the layout and is tested), the screen when several are connected (a saved screen that is unplugged stays listed), width and height sliders with a live preview of a red, an orange and a yellow sample, and a color picker per level. Each change applies at once. Logs: the folder with its months and size, Open in Finder, the retention (a shorter one that deletes months asks first, naming them), and Export all journals… (a zip made with `ditto`). Months past the retention are deleted when the app starts and once a day.
- **Script inspection limits:** `script_inspection` in `rules.json` (optional, defaults compiled in; `import_depth` is a number or `"unlimited"`), edited on the Rules page with Save like the other rules, and shown with what they cost and a warning when the time budget or the one-file cap is 0. `max_file_bytes` moved there from `script-patterns.json`, and the fixed 50 imports per file is gone (the file count budget replaces it). `InspectionBudget` holds, for one classification, the files already read (imports, sourced files and scripts, so loops end) and the budgets used; task files count but are read again by each command that runs them, so `make a && make b` reads both targets. The clock (`InspectionClock`, a fake one in tests) is read before each file and every 4096 tokens while scanning and extracting calls; without the check during extraction a 600 KB file overran a 100 ms budget by half. Scripts run by scripts more than four shells deep are yellow, "nested too deeply". Tests that do not test the budget use a frozen clock, so a slow debug build never turns them yellow.
- **Measured (release, Apple silicon, with the Mac under heavy load, load average about 10):** a typical script of a few KB, 1 to 10 ms; 1 MB of Python (27,700 lines) read in full, about 115 ms; 200 files of 80 KB (16 MB), about 3 s with no budget; with the defaults, about 100 to 107 ms for the last two, then yellow. So with the default 100 ms, a Python file above about 800 KB is "not fully analyzed" before it reaches the 1 MB cap. A shell script is parsed whole before the clock is read between its commands (every 64), and the generic reader checks it every 64 strings: the 1 MB stress files then stop at about 190 to 270 ms instead of 0.9 to 1.7 s. The hook bench was over its 30 ms p95 during that load (35 to 53 ms, against 7 to 17 ms in step 5); to measure again on an idle Mac.

## Phase 8: onboarding, robustness, release

### 8.1 Onboarding and launch at login

- **Goal:** the language screen, a short explanation, an offer to install the hooks, and launch at login through `SMAppService`. Plus the **complete uninstall**.
- **Complete uninstall:** `make uninstall` (and an Uninstall button in the settings) removes, in this order: Tocsin's hook entries, the launch-at-login registration (`Tocsin --uninstall-cleanup` unregisters the `SMAppService` item, so no orphan stays in Login Items), the running app (asked to quit), `Tocsin.app` from `~/Applications`, the hook binary and `tocsin-unhook`, then Application Support. With `KEEP_LOGS=1`, `logs/` is kept and everything else goes.
- **Verify:** delete `settings.json` in Application Support and relaunch. Then run `make uninstall` and check that nothing is left: no hook entries in `/hooks`, nothing under Login Items in System Settings, no `Tocsin.app`, no Application Support folder (or only `logs/` with `KEEP_LOGS=1`).
- **Status:** done. A welcome window opens at first launch, instead of the main window, in four steps: language (two buttons, the texts change at once), the four levels with their colors and the privacy promise, the hooks (state, Install or Repair, the backup made, and the emergency exit's path), and Open at login, on by default. Start marks onboarding done and registers the login item (`SMAppService.mainApp`); closing the window earlier shows it again at the next launch. Opened at login (read from the launch Apple event), the app starts without its main window. The General page gains Open at login (it follows what macOS reports, so removing Tocsin from Login Items turns it off; a pending approval shows a button to System Settings), the hooks' state with Install or Repair (also when the entries point to a missing binary), and Uninstall Tocsin…, a sheet that lists what goes, with Keep the journals.
- **The app carries the hook:** `make app` puts `tocsin-hook` in `Contents/Helpers/` (signed before the bundle) and `tocsin-unhook` in `Contents/Resources/`, so the app installs the hooks itself: copy into `bin/` under a temporary name, self-test from there, then register, as `make install` does. A debug build outside a bundle cannot, and says to run `make install`.
- **Uninstall:** the app and `make uninstall` follow the same order: hook entries (stop when the settings still name `tocsin-hook`), the login item (`Tocsin --uninstall-cleanup` for the script), the app (quit, then removed), its preferences (`io.github.baptistepras.tocsin.plist`, removed by path so a test run with another `HOME` never touches the real one), then Application Support, or all of it but `logs/`. `Installation` in TocsinCore holds the file side (placing the helpers, removing the hooks, removing the files) and is tested.

### 8.2 Hook health and Repair

- **Goal:** watch `~/.claude/settings.json` (a `DispatchSource` file watch, no polling). If Tocsin's entries are missing or modified, show a warning with a Repair button. While the hooks are installed, also check at launch and on each settings change that the hook binary exists and runs (`self-test`). If not, show a red warning with two buttons: Repair (reinstall the binary) and Remove the hooks.
- **Verify:** remove the hook entries by hand and watch the warning appear. Then rename the installed binary and watch the binary warning appear.
- **Status:** done. `FileWatcher` (TocsinCore, tested) turns kernel vnode events into one call per burst: on `settings.json` (in place or replaced by a rename), its folder (the file created or deleted), the real file and its folder when it is a symlink, and `bin/`. Watches open again after each event, so a replaced file stays watched. Each event costs a `stat`: the settings are read again only when their fingerprint (inode, size, modification time) changed, and the self-test runs at launch, after an install, when the settings change, and when the binary's fingerprint changes; never while nothing happens, and only while the entries are there. It is killed after 10 s. When the entries are missing or changed, a warning strip tops every page but General (which shows the full state): orange with Install or Repair. When the entries point to a binary that is missing or fails its self-test, the strip is red with Repair (copies the app's binary again, self-tests, registers) and Remove the hooks. A loss that lasts 2 s (so `make uninstall` quitting the app does not count) opens the main window, once per loss; also at launch, even when opened at login, unless the welcome screen is pending.

### 8.3 Log retention, compression and size

- **Goal:** delete journals older than the retention period, and optionally compress older ones, at launch and on wake. No timer.
- **Retention (decided 2026-12-15):** a whole number and a unit: hours, days, weeks or months. The same bounds for every unit (1 to 120). Default 6 months. Replaces `logs.retention_months`, which is still read from older settings files.
- **Compression (decided 2026-12-15):** a checkbox, off means nothing is ever compressed. When on, its own whole number and unit, independent of the retention's (keep 3 days, compress after 48 hours is valid). Compressed journals are gzip, read back on demand by the history.
- **Compression must come strictly before deletion.** Compare real durations, not numbers: 48 hours against 3 days is 2 days against 3. Months have no fixed length, so the check is conservative: the longest the compression delay can be (a month counted as 31 days) must be shorter than the shortest the retention can be (a month counted as 28 days). So 4 weeks before 1 month is refused, since February has exactly 4 weeks. Days are counted as 24 hours. The settings window refuses an invalid pair and says why; a hand-edited invalid pair turns compression off and reports it.
- **Finer files:** hours and days cannot be removed from monthly files. Journals therefore need a finer rotation (one file per day, in the monthly folder, is the likely choice), or deletion trims lines from the oldest file. Decide here, and update `JournalStore`, `findEntry`, `docs/log-format.md` and `docs/storage.md`.
- **Smaller entries (decided 2026-12-15):** decision and post entries stop copying the command, rules and other pre event fields: they keep `ref` and their own fields, and readers join them through `CallLog`. Measured on 2026-12-15: about 1 MB per hour of heavy use, a median entry of 1 KB and a mean of 2.7 KB, because a long command is written up to six times (pre, decision, post, and the color journal copies). Together with compression, six months of heavy use should drop from about 1 GB to about 50 MB.
- **Settings UI:** the Logs section of the settings window (7.4) shows retention and compression with these rules.
- **Verify:** add fake old journals, then relaunch: the oldest are deleted and the middle ones compressed. Try keep 3 days with compress after 48 hours (accepted) and keep 1 month with compress after 4 weeks (refused, with the reason).
- **Status:** done. Journals are daily: `logs/2026-12/2026-12-18/all.jsonl`, so retention and compression work on whole days (a day goes once it ended longer ago than the retention, so at least that much stays). The first pass splits the month-long journals into days by each line's timestamp (readers read them until then). Compression writes `all.jsonl.gz` with the zlib that ships with macOS (`Gzip`, tested), under the plain file's lock, and removes the plain file only once the copy is in place; today is never compressed, and a late line joins the compressed copy at the next pass. Readers (history, `findEntry` over today and yesterday) read both. `LogSettings` has `retention`, `compress` and `compress_after` (`LogDuration`: 1 to 120 and a unit), reads an older `retention_months`, and `effectiveCompressAfter` is nil for a pair that breaks the order. The Logs page: Keep journals for (number, stepper, unit), Compress older journals with its delay, a refusal with the reason, a warning for a hand-edited pair, the usage in days, and a confirmation naming the days a change deletes. Maintenance runs at launch and on wake (the daily timer of 7.4 is gone), and once more after each change.
- **Smaller entries, measured on 2026-12-18** on a copy of 3.7 MB of real journals: compact follow-ups bring them to 2.0 MB, and gzip to 0.41 MB, about 9 times smaller in all (gzip alone: 0.45 MB). Six months of heavy use should thus take about 110 MB compressed rather than the 50 MB hoped for; the plain `all.jsonl` still dominates. Follow-ups keep `tool_use_id`, short and handy to find a call by hand. Journals already written are not rewritten.

### 8.4 Performance audit

- **Goal:** SPEC 13: idle CPU about 0 %, RAM under 60 MB, hook under 30 ms for non-red events, script inspection under 10 ms for typical scripts.
- **Files:** `docs/performance.md` with the measurements.
- **Verify:** the numbers in `docs/performance.md`, which you can reproduce with the commands given there.
- **Status:** done, measured on 2026-12-18 on an idle Apple M5 (`docs/performance.md`). At rest: 0.22 s of CPU in 5 minutes (0.07 %), 41 to 44 MB, and no timer (sockets, file events, wake notifications, and timers only while a banner shows). The hook: 7 to 17 ms at p95 for every non-red event (35 to 53 ms under heavy load in 7.4). Typical scripts: 0.2 to 4 ms. The analysis of the calls found in a file now looks at the clock every 64 calls, so a 1 MB file of calls stops at 103 ms rather than 161 ms (tested); a shell script is still parsed whole, about 20 ms per MB over the budget. Ordinary Python reads at about 5 MB per second, so 100 ms read scripts up to about 500 KB (14,000 lines) in full; the defaults became 200 ms, which reads any ordinary script up to the 1 MB cap, and an import depth of 2 (decided 2026-12-18).

### 8.5 Documentation and first release

- **Goal:** `docs/manual-tests.md` complete (including the emergency exit drill and the complete uninstall), READMEs updated (screenshots, final install and uninstall steps, emergency exit, limits), and a `v0.1.0` tag.
- **Anyone can install it (decided 2026-12-16):** a person who clones the repository can build and install the app on their Mac with the README alone: requirements (macOS 14, Command Line Tools or Xcode, Claude Code), `make install`, what it changes in `~/.claude/settings.json`, how to uninstall, the emergency exit. Nothing in the build may depend on this machine (no user paths, no iCloud assumption).
- **README contents:** what Tocsin does and why, how it works (hook, app, levels, script inspection, always allow, journals), every option with its default (banners, levels and colors, timeout, retention and compression, language, Dock icon, rules), screenshots, limits, and a pointer to the guide for AI agents below. Both READMEs, kept in step.
- **A guide for AI agents (decided 2026-12-16):** one self-contained document, for example `docs/AGENTS.md` (with a root `AGENTS.md` or `CLAUDE.md` pointing to it if a root file is needed), that any coding agent can be given to adapt Tocsin. It holds the architecture and where each thing lives, how to build, test and install (`make test`, the corpus, the snapshot option), the code and documentation conventions, the invariants not to break (the hook never blocks on its own failure, tool protection is never allowlisted, atomic writes, the emergency exit, privacy of journals), how to add a rule, a language or a setting, and a reminder of the license (PolyForm Noncommercial: no commercial use, keep the notice) as a rule the agent must follow. The README says this document exists and what it is for.
- **A clean final state (decided 2026-12-16):** default settings and rules in `Data/`, no journal, allowlist or personal file in the repository, fixtures anonymized, no dead code, no stray debug output, comments and docs current. Keep the root short: move what can go into `docs/`, `scripts/` or `Resources/` (for example `plan.md` into `docs/`, once it is no longer the working plan), and check `.gitignore` covers `build/` and `.build/`.
- **Known small issue to fix:** on a case-insensitive disk, a culprit in a Makefile reads `makefile:23`, since `makefile` is looked for before `Makefile` (as make does) and finds it. Show the file's real name.
- **Verify:** follow the README install section on a clean clone, then the uninstall section. Give the agent guide to a fresh agent with a small change to make (a new rule, a new setting) and check it needs nothing else. List the root and the tracked files (`git ls-files`) and check nothing is personal, generated or out of place.
- **Status:** done on 2026-12-18. The defaults became an import depth of 2 and a 200 ms budget (after 8.4). Every interface text was reread in both languages and made impersonal (no "you", "tu" or "vous", infinitives rather than French imperatives); the Compression row reads "Compress journals older than"; counts that can be 1 have a `.one` form (`Localizer.tr(_:count:)`, checked by the strings test); dates in banners, the Running page and Always allowed follow the chosen language, not the system's. A found Makefile shows the name its folder lists (`Makefile:23`, not `makefile:23`), tested on a case-insensitive virtual disk. READMEs rewritten in step: screenshots (`docs/images/`, drawn by the snapshot options, which gained `--en`), requirements, install and uninstall, every option with its default, the emergency exit, privacy and performance, limits, and the agent guide. `docs/AGENTS.md` is the guide for coding agents (architecture, commands, conventions, invariants, recipes for a rule, a setting, a language and a script language, the license rule), with `AGENTS.md` and `CLAUDE.md` at the root pointing to it. The plan moved to `docs/plan.md`. `docs/manual-tests.md` gained the emergency exit drill, the clean-clone install and the interface texts. Version 0.1.0. The tracked files hold no personal path (homes are `/Users/user`), and the files to commit, copied to a folder outside the repository, build and pass every test there.

## Push points

- After 0.1: first push (repository creation).
- At the end of each phase: one push. Inside a phase, commits stay local unless a step is large.
- End of phase 8: the `v0.1.0` tag, pushed with the branch.

## Future work

- Linux port (core and hook as they are, a GTK or Qt front end, a Unix socket) and Windows port (named pipe, PowerShell-first classification).
- Unsigned prebuilt releases, with Gatekeeper instructions (`xattr -dr com.apple.quarantine`, or right-click Open).
- A Homebrew tap (`brew install --cask`).
- Notarized builds, if a paid developer account ever becomes worth it.
- Watching commands typed by hand in your own terminals (a zsh `preexec` hook), as an opt-in.
- Cover other agents that support hooks (for example Codex or Gemini CLI) with the same core.
- Deeper script analysis: constant propagation for simple variables, and package imports that resolve outside the project.
- Statistics view (commands per project, most frequent rules) to help tune the rules.
- Import and export of rules and allowlists, to share rule sets.
