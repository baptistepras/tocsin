# Tocsin

*[Version française](README.fr.md)*

**Watch, log and gate every command Claude Code runs on your Mac.**

A tocsin is the bell that was rung to warn of danger. Tocsin is a small native macOS app that sits beside [Claude Code](https://code.claude.com). It records every command Claude runs, across all your terminals and projects. It shows a short banner for the commands worth knowing about, and it blocks the dangerous ones until you click Allow or Deny.

> **Status: in development.** Nothing is usable yet. See [plan.md](plan.md) for progress.
>
> **Claude Code blocks every command?** See [Emergency exit](#emergency-exit).

<!-- Screenshots will go here. -->

## Why

Claude Code in auto mode runs dozens of commands per prompt. They are shown in the terminal, but folded, dense and fast, so in practice nobody reads them. Some of them matter: a `git push`, an `rm -rf`, a `brew install`, a `caffeinate` left running for 48 hours.

Tocsin gives you a **semi-automatic mode**: Claude keeps working on its own, and you keep control over what matters.

## How it works

Tocsin registers [hooks](https://code.claude.com/docs/en/hooks) in your user-level Claude Code settings. Before each tool call, a small compiled binary (`tocsin-hook`) classifies the command with local rules, writes it to the journal, and tells the app. Only red commands wait for your answer. For everything else, the hook returns no decision, so Claude Code's own permission behavior is unchanged ([how the hook works](docs/hook.md)).

| Level | Meaning | Banner | Blocks |
|---|---|---|---|
| 🔴 Red | Can irreversibly harm your Mac or your projects: deletions, overwrites, `git push` / `reset`, downloads, package installs, system settings, writes outside the project, reading secrets | Stays until you decide, or until the timeout | Yes |
| 🟠 Orange | A red command you chose to always allow | A few seconds | No |
| 🟡 Yellow | Worth knowing: scripts Tocsin cannot read, background jobs, reversible git operations, killing processes | A few seconds | No |
| ⚪ Normal | Everything else | None, journal only | No |

When a command runs a script (Python, JavaScript, shell, R, Julia, notebooks, Makefiles, `package.json` scripts and more), Tocsin reads the script and checks the commands it executes. A literal `rm -rf` on line 42 of `train.py` makes the whole command red, and the banner says `train.py:42 rm -rf`.

If you do not answer in time, or if the app is not running, Claude Code falls back to its usual prompt in the terminal. A command is never silently allowed because Tocsin failed.

The rules are plain JSON ([format](docs/rules-format.md)). You can move rules between levels, add your own, and test any command in the settings.

## Install from source

Requirements: macOS 14 or later, and the Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

```sh
git clone https://github.com/baptistepras/tocsin.git
cd tocsin
make install
```

`make install` builds the app and the hook, copies `Tocsin.app` to `~/Applications`, and adds Tocsin's hooks to `~/.claude/settings.json`. It makes a timestamped backup of that file first, and prints exactly what changed. Your other settings are not touched.

On first launch, Tocsin asks for its language, explains the levels, checks the hooks (it can install or repair them itself, with the same backup) and asks whether to open at login. Opened at login, it starts without its window. The app shows a banner for each yellow, orange and red call, and a main window with the history, what still runs, the rules and the settings. The app watches Claude Code's settings and the hook binary: if the hooks disappear (a Claude Code update that rewrote the file, for example) or the binary stops working, it opens its window with a warning and a Repair button. From a terminal, to see whether the hooks are in place and the binary works, run `"$HOME/Library/Application Support/Tocsin/bin/tocsin-hook" check-hooks`.

The app is signed ad hoc for your own Mac. It is not notarized, which does not matter when you build it yourself.

## Uninstall

```sh
make uninstall              # removes everything Tocsin installed
make uninstall KEEP_LOGS=1  # same, but keeps your journals
```

This removes, in order: Tocsin's hook entries in `~/.claude/settings.json` (and nothing else from that file), the launch-at-login item, `Tocsin.app` and its preferences, the hook binary, and `~/Library/Application Support/Tocsin/`. You can also uninstall from the app: General > Uninstall Tocsin…, with a choice to keep the journals.

## Emergency exit

To fail safe, Tocsin asks Claude Code to block a command if the hook crashes. The flip side: if the hook binary is broken or deleted, **every** Bash command in every project is blocked, and Claude cannot fix it for you. Open a normal terminal (not Claude Code) and use any of these:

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

## Privacy

- **No network access** at runtime, and no telemetry. Classification is rule-based: no AI and no API calls.
- Everything stays in `~/Library/Application Support/Tocsin/`: rules, settings and journals (JSONL, one folder per day, kept 6 months by default, and optionally gzipped after a delay you choose). The files are described in [docs/storage.md](docs/storage.md).

## Limitations

- Script inspection is **static analysis only**. Tocsin sees literal commands in the code. Commands built at runtime, obfuscated code, compiled binaries and code more than one import away cannot be fully analyzed; they are flagged yellow with a note.
- Paths stored in variables or computed at runtime may not be resolved. `cd` is followed through a command line, but after `cd "$DIR"` relative paths are unknown.
- A command that reads a secret explicitly (`cat .env`, `head ~/.ssh/id_rsa`) is red. A recursive search over a folder that contains secrets (`grep -r token .`, `rg x ~`) is only yellow, flagged "may read secrets". Note that `rg` skips hidden and `.gitignore`d files by default.
- The rules are heuristics. Expect to tune them during the first days, with the "Test a command" field and the rules editor.
- Tocsin sees Claude Code's tool calls only, not the commands you type yourself.

## Roadmap

See [plan.md](plan.md). Later: prebuilt releases, a Homebrew tap, Linux and Windows ports. The engine, the rules and the test corpus are designed to be portable.

## License

Tocsin is **source-available and free for noncommercial use**, under the [PolyForm Noncommercial License 1.0.0](LICENSE). It is not open source in the OSI sense: commercial use needs a separate license from the author.

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).
