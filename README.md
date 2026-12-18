# Tocsin

*[Version française](README.fr.md)*

**Watch, log and gate every command Claude Code runs on your Mac.**

A tocsin is the bell that was rung to warn of danger. Tocsin is a small native macOS app that sits beside [Claude Code](https://code.claude.com). It records every command Claude runs, across all your terminals and projects. It shows a short banner for the commands worth knowing about, and it blocks the dangerous ones until you click Allow or Deny.

> **Version 0.1.0**, for macOS 14 or later, built from source.
>
> **Claude Code blocks every command?** See [Emergency exit](#emergency-exit).

<p align="center">
  <img src="docs/images/banners-en.png" width="400" alt="Banners: a red git push waiting for Allow or Deny, the Always allow choices, a yellow script, an orange call already allowed, and a call answered in the terminal">
</p>

![The History page: every call with its time, project, command and outcome, filtered by level, project, session and date](docs/images/history-en.png)

## Why

Claude Code in auto mode runs dozens of commands per prompt. They are shown in the terminal, but folded, dense and fast, so in practice nobody reads them. Some of them matter: a `git push`, an `rm -rf`, a `brew install`, a `caffeinate` left running for 48 hours.

Tocsin gives you a **semi-automatic mode**: Claude keeps working on its own, and you keep control over what matters.

## How it works

Tocsin registers [hooks](https://code.claude.com/docs/en/hooks) in your user-level Claude Code settings. Before each tool call, a small compiled binary (`tocsin-hook`) classifies the call with local rules, writes it to the journal, and tells the app. Only red calls wait for your answer. For everything else, the hook returns no decision, so Claude Code's own permission behavior is unchanged ([how the hook works](docs/hook.md)).

| Level | Meaning | Banner | Blocks |
|---|---|---|---|
| 🔴 Red | Can irreversibly harm your Mac or your projects: deletions, overwrites, `git push` / `reset`, downloads, package installs, system settings, writes outside the project, reading secrets | Stays until you decide, or until the timeout | Yes |
| 🟠 Orange | A red command you chose to always allow | A few seconds | No |
| 🟡 Yellow | Worth knowing: scripts Tocsin cannot fully read, background jobs, reversible git operations, killing processes | A few seconds | No |
| ⚪ Normal | Everything else | None, journal only | No |

- **Scripts.** When a command runs a script (shell, Python, JavaScript and TypeScript, Ruby, Perl, PHP, Lua, R, Julia, Swift, Go, Rust, Java, Kotlin, C and C++, PowerShell, Jupyter notebooks, Makefiles, `package.json` scripts, justfiles), Tocsin reads it, and the local files it imports, and checks the commands they run. A literal `rm -rf` on line 42 of `train.py` makes the whole command red, and the banner says `train.py:42 rm -rf` ([script inspection](docs/script-inspection.md)).
- **Files and web.** File edits, web fetches and searches are classified too: writing outside the project or to your shell, Git or SSH configuration is red, and so is reading a secret (`.env`, SSH keys).
- **Always allow.** A red banner offers to always allow the exact command in this project, its rule in this project, or its rule everywhere. The call then shows an orange banner and runs. The Always allowed page lists these entries, with how often each was used, and revokes them.
- **Journals.** Every call is written to JSON Lines files, one folder per day ([format](docs/log-format.md)). The History page reads them back, with filters and CSV or Markdown export.
- **Fail safe.** If you do not answer in time, or if the app is not running, Claude Code falls back to its usual prompt in the terminal. A command is never silently allowed because Tocsin failed.
- **Tool protection.** Commands that would change Claude Code's settings or hooks, or Tocsin itself, are always red and can never be always allowed, so Claude cannot switch Tocsin off without asking.

## Install

Requirements:

- macOS 14 or later;
- the Xcode Command Line Tools (`xcode-select --install`), or Xcode;
- [Claude Code](https://code.claude.com).

```sh
git clone https://github.com/baptistepras/tocsin.git
cd tocsin
make install
```

`make install` builds the app and the hook, copies `Tocsin.app` to `~/Applications`, and adds Tocsin's hook entries to `~/.claude/settings.json`. It makes a timestamped backup of that file first (`settings.json.tocsin-backup-<date>`), and prints exactly what changed. Your other settings are not touched. The hook binary goes to `~/Library/Application Support/Tocsin/bin/`.

On first launch, Tocsin asks for its language, explains the levels, checks the hooks (it can install or repair them itself, with the same backup) and asks whether to open at login. Opened at login, it starts without its window.

The app watches Claude Code's settings and the hook binary. If the hooks disappear (a Claude Code update that rewrote the file, for example) or the binary stops working, it opens its window with a warning and a Repair button. From a terminal, `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" check-hooks` says whether the hooks are in place and the binary works.

The app is signed ad hoc for your own Mac. It is not notarized, which does not matter when you build it yourself.

## Options

Every option is in the main window (Tocsin > Settings…, ⌘,) and applies at once. The files behind them are described in [docs/storage.md](docs/storage.md).

| Page | Option | Default |
| --- | --- | --- |
| General | Language | asked at first launch (English or French) |
| General | Open at login | on |
| General | Show in the Dock, on the desktop, in the menu bar | Dock and desktop on, menu bar off |
| General | Protections off: red calls no longer block, but still get a banner and a journal entry (tool protection still blocks) | off |
| Banners | How long yellow and orange banners stay (0 keeps them until closed) | 5 s each |
| Banners | Red blocking timeout, before the terminal asks instead (0 waits up to Claude Code's 24 hours) | 120 s |
| Banners | Sound for red banners | off |
| Banners | Banners shown at once (the others wait below, red first) | 3 |
| Banners | Position: six presets, or placed by hand on any screen | top right |
| Banners | Size | 380 × 96 points |
| Banners | Colors | red `#E5484D`, orange `#F76B15`, yellow `#FFC53D` |
| Logs | Retention, in hours, days, weeks or months: a day is deleted once it ended longer ago | 6 months |
| Logs | Compression of past days' journals with gzip, about 10 times smaller, after a delay that must be shorter than the retention | off; after 7 days when on |
| Rules | Level of each rule (drag it to another column), new rules, safe and secret paths, and a field to test any command | the defaults in [Data/rules.json](Data/rules.json) |
| Rules | Script inspection: import depth, and per-command budgets of time, total size, file count and file size | 2 levels, 200 ms, 16 MB, 200 files, 1 MB |

The rules are plain JSON ([format](docs/rules-format.md)), saved to `~/Library/Application Support/Tocsin/rules.json` once you change them; Reset to defaults deletes that file.

## Uninstall

From the app: General > Uninstall Tocsin…, with a choice to keep the journals. Or from the repository:

```sh
make uninstall              # removes everything Tocsin installed
make uninstall KEEP_LOGS=1  # same, but keeps your journals
```

This removes, in order: Tocsin's hook entries in `~/.claude/settings.json` (and nothing else from that file, after a backup), the launch-at-login item, `Tocsin.app` and its preferences, the hook binary, and `~/Library/Application Support/Tocsin/`.

## Emergency exit

To fail safe, Tocsin registers its hooks so that Claude Code blocks a call when the hook cannot run. The flip side: if the hook binary is broken or deleted, **every** Bash command in every project is blocked, and Claude cannot fix it for you. The app warns about it and offers Repair. Without the app, open a normal terminal (not Claude Code) and use any of these:

```sh
# 1. If the hook binary still works
"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" uninstall-hooks

# 2. Standalone script that does not need the hook binary
"$HOME/Library/Application Support/Tocsin/bin/tocsin-unhook"
# or, from your clone of this repository
sh scripts/tocsin-unhook
```

Both remove only Tocsin's entries, keep a copy of the previous file next to it (`settings.json.tocsin-backup-<date>`), and change nothing if the file is not valid JSON. A running Claude Code session picks up the change at once, with no restart.

3. By hand: open `~/.claude/settings.json` in any text editor and delete the hook entries whose `command` contains `tocsin-hook`. As a quick temporary switch, you can instead add `"disableAllHooks": true` at the top level (it disables all your hooks, not just Tocsin's).

Then run `make install` again when you are ready.

## Privacy and performance

- **No network access** at runtime, and no telemetry. Classification is rule-based: no AI and no API calls.
- Everything stays in `~/Library/Application Support/Tocsin/`: rules, settings and journals. Journals are readable by you only.
- At rest, Tocsin uses no CPU (no timer, no polling) and about 45 MB of memory. The hook takes 7 to 17 ms per call on an idle Mac ([measurements](docs/performance.md)).

## Limitations

- Script inspection is **static analysis only**. Tocsin sees literal commands in the code. Commands built at runtime, obfuscated code, compiled binaries, installed packages and code more import levels away than the depth setting cannot be fully analyzed; such calls are flagged yellow with a note.
- Paths stored in variables or computed at runtime may not be resolved. `cd` is followed through a command line, but after `cd "$DIR"` relative paths are unknown.
- A command that reads a secret explicitly (`cat .env`, `head ~/.ssh/id_rsa`) is red. A recursive search over a folder that contains secrets (`grep -r token .`, `rg x ~`) is only yellow, flagged "may read secrets". Note that `rg` skips hidden and `.gitignore`d files by default.
- The rules are heuristics. Expect to tune them during the first days, with the "Test a command" field and the rules editor.
- Tocsin sees Claude Code's tool calls only, not the commands you type yourself.
- macOS only for now.

## Documentation

- [docs/hook.md](docs/hook.md): what the hook does with each event, and its commands.
- [docs/script-inspection.md](docs/script-inspection.md): how scripts are read, and the budgets.
- [docs/rules-format.md](docs/rules-format.md), [docs/log-format.md](docs/log-format.md), [docs/storage.md](docs/storage.md): the files.
- [docs/manual-tests.md](docs/manual-tests.md): the checklist for what only a person can check.
- [docs/performance.md](docs/performance.md): the measurements.
- [docs/SPEC.md](docs/SPEC.md) and [docs/plan.md](docs/plan.md): the design, and how version 0.1.0 was built.

**Changing Tocsin with an AI coding agent?** Give it [docs/AGENTS.md](docs/AGENTS.md) (also linked from `AGENTS.md` and `CLAUDE.md` at the root). It holds the architecture, the build and test commands, the conventions, the invariants not to break, recipes to add a rule, a setting or a language, and the license rule the agent must follow.

## Roadmap

Later: prebuilt releases, a Homebrew tap, Linux and Windows ports, other agents that support hooks. The engine, the rules and the test corpus are designed to be portable. See "Future work" in [docs/plan.md](docs/plan.md).

## License

Tocsin is **source-available and free for noncommercial use**, under the [PolyForm Noncommercial License 1.0.0](LICENSE). It is not open source in the OSI sense: commercial use needs a separate license from the author.

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).
