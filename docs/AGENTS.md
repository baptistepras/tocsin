# Guide for AI coding agents

This document is for an AI coding agent (Claude Code, Codex or any other) asked to change Tocsin. It is self-contained: read it whole before the first change. Humans can read it too; [CONTRIBUTING.md](../CONTRIBUTING.md) says the same things more briefly.

## License: a rule to follow

Tocsin is under the [PolyForm Noncommercial License 1.0.0](../LICENSE). Any change you make stays under it:

- Do not help use Tocsin, or a work derived from it, commercially. Commercial use needs a separate license from the author.
- Keep the `Required Notice` line of `LICENSE`, and keep `LICENSE` with any copy or derived work.
- Do not relicense files, remove the license or add code under an incompatible license.

## What Tocsin is

A macOS app plus a small binary that Claude Code runs as a hook on every tool call. The hook classifies the call (red, orange, yellow, normal) with local rules, writes it to the journals, and tells the app. Only red calls wait for an answer, in a banner; everything else runs as usual. [README.md](../README.md) describes it for users, and [SPEC.md](SPEC.md) is the design reference, with dated amendments.

## Where things live

| Path | What it holds |
| --- | --- |
| `Sources/TocsinCore/` | The engine, shared by the hook and the app. Foundation only: no AppKit or SwiftUI, so it can be ported. |
| `TocsinCore/Shell/` | The shell lexer and parser (`ShellParser`). |
| `TocsinCore/Classifier/` | `Classifier` (entry point), `ShellAnalyzer` (one command at a time), paths, `FileSystemProbe` (real or virtual disk). |
| `TocsinCore/Rules/` | `RuleSet` (the `rules.json` model), `RuleBook` (compiled rules), patterns, locked rules, script inspection limits. |
| `TocsinCore/Scripts/` | Script inspection: language catalog, code scanner, call extraction, Makefile, justfile, notebooks, task runners. |
| `TocsinCore/Log/` | Journals: entries, daily files under `flock`, gzip, maintenance (retention, compression), history reading. |
| `TocsinCore/Storage/` | Settings, the Application Support layout, atomic writes, file watching. |
| `TocsinCore/Install/` | Editing `~/.claude/settings.json` (hook entries, backups, diffs), installing and removing files. |
| `TocsinCore/IPC/` | The Unix socket between the hook and the app ([ipc-protocol.md](ipc-protocol.md)). |
| `Sources/tocsin-hook/` | The hook binary: reads the event on standard input, answers on standard output. Also `check-hooks`, `install-hooks`, `uninstall-hooks`, `self-test`. |
| `Sources/Tocsin/` | The SwiftUI and AppKit app: banners, main window pages, settings, onboarding, hook health, uninstall. `AppModel` holds the state. |
| `Sources/tocsin-bench/`, `Sources/tocsin-stress/` | Timing and concurrency helpers for `make bench` and the tests; not shipped. |
| `Data/` | Default rules (`rules.json`), locked rules, script language patterns, default settings. Compiled into `TocsinCore/Generated/EmbeddedData.swift` by `make embed`. |
| `Resources/` | `Info.plist`, the icon, and the interface strings: `en.lproj/Localizable.strings`, `fr.lproj/Localizable.strings` and `fr.lproj/Rules.strings` (French rule descriptions). |
| `Tests/TocsinCoreTests/` | Swift Testing suites. |
| `Tests/corpus/` | The classifier corpus: language-agnostic JSON cases ([README](../Tests/corpus/README.md)). |
| `Tests/fixtures/` | Real hook payloads, Claude Code settings files, scripts and transcripts, anonymized. |
| `scripts/` | Install, uninstall, app bundling, the standalone `tocsin-unhook`, benchmarks. |
| `docs/` | Formats ([rules](rules-format.md), [journals](log-format.md), [storage](storage.md)), [hook](hook.md), [script inspection](script-inspection.md), [performance](performance.md), [manual tests](manual-tests.md), the [plan](plan.md) that built version 0.1.0. |

## Build, test, install

Requirements: macOS 14 or later and the Xcode Command Line Tools. Xcode is not needed.

```sh
make test       # every test suite, then the corpus count; regenerates EmbeddedData.swift first
make bench      # release timings: script inspection and the hook (fails over budget)
make app        # build/Tocsin.app, signed ad hoc, with the hook inside
make install    # build, copy to ~/Applications, install the hooks (backup first)
make uninstall  # remove everything; KEEP_LOGS=1 keeps the journals
```

Run one suite with `swift test --filter <SuiteTypeName>`. With the Command Line Tools alone, add the flags the `Makefile` puts in `TEST_FLAGS`.

To see the interface without installing, a debug build draws pages into images: `swift build --product Tocsin`, then

```sh
.build/debug/Tocsin --snapshot-main out.png [--en|--fr] [--dark] [--general|--allowed|--files|--rules|--banners|--logs] [--height N]
.build/debug/Tocsin --snapshot-banners out.png [--en|--fr] [--dark]
.build/debug/Tocsin --snapshot-onboarding out.png [--en|--fr] [--dark] [--step 0-3]
```

Look at the image after any interface change, in both languages.

## Conventions

- **Language.** Everything is in American English (code, comments, docs, commit messages), except `README.fr.md` and the French `.strings` files.
- **Comments.** Short and plain, before a block or at the end of a line. No decorative separators. Each function gets a doc comment of one or two sentences, without parameter or return sections.
- **Types.** Explicit types on declarations and in every function signature.
- **Tests.** Swift Testing (`import Testing`). In test files, import `@testable import TocsinTestSupport` and `@testable import TocsinCore`, never `import Foundation` directly: the Command Line Tools lack the module that makes it work next to `Testing`.
- **Data, not code.** Rules and language patterns live in `Data/`. After editing `Data/`, run `make embed` (or `make test`) and commit both the data and `EmbeddedData.swift`; a test fails when they differ.
- **Interface text.** Every string goes through `Localizer.tr` with a key present in both `Localizable.strings` files (a test checks that every key is used and exists). Texts are impersonal: no "you", no "tu" or "vous", no imperative in French (an infinitive instead). A count that can be 1 uses `tr(key, count:)` with a `.one` form of the key.
- **Docs.** A change of behavior updates its doc in the same change: `docs/storage.md` for settings, `docs/rules-format.md` for rules, `docs/log-format.md` for journals, `docs/manual-tests.md` for what only a person can check, and both READMEs, kept in step. A change to the design gets a dated amendment in `docs/SPEC.md`.
- **Commits.** [Conventional Commits](https://www.conventionalcommits.org/): `feat:`, `fix:`, `docs:`, `test:`, `refactor:`, `chore:`.

## Invariants not to break

- **The hook never lets a red call through on its own failure, and never hangs.** Anything it can catch (bad input, rules that do not load, a dead app, a timeout) ends in `ask`: Claude Code's own prompt in the terminal. Never a silent allow. Its exit status is always 0, and it never waits longer than the red timeout ([hook.md](hook.md)).
- **The emergency exit keeps working.** If the hook binary is missing, Claude Code blocks every Bash call. `scripts/tocsin-unhook` must stay a standalone shell script that removes only Tocsin's entries, keeps a backup and changes nothing in a file that is not valid JSON, with no dependency on the hook or the app. `tocsin-hook uninstall-hooks` does the same.
- **Tool protection is locked.** The rules in `Data/locked-rules.json` and `smart.tool-protection` (writing to Claude Code's settings or hooks, or to Tocsin itself) are always red, cannot be switched off, lowered or always allowed, and still block with protections off. Do not add a way around them.
- **Claude Code's settings are edited with care.** Back up first, touch only Tocsin's own entries, refuse a file that is not valid JSON, keep the user's formatting, and write atomically. Every Tocsin file (settings, rules, allowlist) is written with `AtomicFile`.
- **Journals are private and append-only.** Files `0600`, folders `0700`, one line per entry under `flock`, never rewritten except by maintenance (splitting legacy months, compressing a finished day). They never leave the Mac.
- **No network, no telemetry.** Tocsin never opens a network connection at runtime. Classification is rule-based: no AI and no API calls.
- **Fast and quiet.** The hook stays under 30 ms at p95 for non-red events, and typical scripts under 10 ms (`make bench`). At rest, the app runs no timer and polls nothing: sockets, file events and notifications only ([performance.md](performance.md)).
- **`TocsinCore` stays platform-neutral.** Foundation only, so the engine, the rules and the corpus can be ported.

## Recipes

### Add or change a rule

1. Add the entry to `simple_rules` in `Data/rules.json`: `id` (`family.name`), `level`, `pattern`, `description` ([pattern syntax](rules-format.md)).
2. Add its French description to `Resources/fr.lproj/Rules.strings`, under the same id (a test checks that every rule has one).
3. Add corpus cases to `Tests/corpus/simple-rules.json` (or the file that fits): the command at its level, and the read-only variants that must stay normal.
4. `make test`. Rules that users already saved in their own `rules.json` are not changed: they get the new defaults only if they reset to defaults.

A rule that needs logic (paths, scripts, context) is a smart rule: an id in `SmartRuleCatalog`, its check in the classifier, its entry in `smart_rules`, and tests.

### Add a setting

1. Add the property to `Settings` in `Sources/TocsinCore/Storage/Settings.swift`: its coding key in snake_case, its line in `init(from:)` (with `else: base?.…`, so a file without the key keeps the default) and in `encode(to:)`, and its check if it has a range.
2. Add its default to `Data/settings.json`, then `make embed`.
3. Add the control to the page that fits in `Sources/Tocsin/Settings/` (or `GeneralView`), reading `model.settings` and writing with `model.update { … }`.
4. Add its strings in both languages, its row in [storage.md](storage.md), a test in `StorageTests`, and the option with its default in both READMEs.

### Add a language

1. Add the case to `Settings.Language` (its raw value is the language code).
2. Add `Resources/<code>.lproj/Localizable.strings` with every key of the English file, and `Rules.strings` with every rule id.
3. Add the code to `CFBundleLocalizations` in `Resources/Info.plist`, and to the loop in `scripts/make_app.sh` that copies the `.lproj` folders.
4. Check `Localizer.tr(_:count:)` for the language's singular rule, and the date formats in the snapshots.

### Add a script language

Language patterns are data: an entry in `languages` of `Data/script-patterns.json` (extensions, shebangs, interpreters, comment and string syntax, the calls that run commands, imports, native file operations); the other languages there are the examples to follow. Add a fixture script and corpus cases in `Tests/corpus/scripts-languages.json`, and the language to [script-inspection.md](script-inspection.md).

## Before you finish

- `make test` passes, and `make app` builds without warnings.
- After an interface change, the snapshots look right in English and French.
- After a change to the hook or the classifier, `make bench` stays within budget.
- The docs that describe what changed are current, in both READMEs when users see it.
