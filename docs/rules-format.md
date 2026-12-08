# Rules file format

Tocsin's rules are data. The defaults live in [`Data/rules.json`](../Data/rules.json), are compiled into the app and the hook (`make embed`), and are the starting point of your own copy in `~/Library/Application Support/Tocsin/rules.json`. This page describes that file. The settings window edits it for you; you only need this page to edit it by hand or to contribute default rules.

A file that does not validate is refused as a whole, with every problem listed at once, and Tocsin keeps the last valid rules.

## Overview

```json
{
  "version": 1,
  "simple_rules": [ … ],
  "smart_rules": [ … ],
  "safe_paths": [ … ],
  "secret_paths": [ … ],
  "secret_exceptions": [ … ],
  "personal_config_paths": [ … ],
  "protected_paths": [ … ],
  "info_arguments": [ … ],
  "commands": { … }
}
```

Every key is required. Unknown keys are refused, so a typo such as `"levl"` is reported instead of silently ignored.

## Levels

`red`, `yellow` or `normal`. Orange is not a rule level: a command is orange when it is red and every red reason is covered by "always allow".

A command takes the highest level of all its matches. One exception: **when a normal simple rule matches a command, it wins over the other simple rules matching that same command.** This is how read-only variants stay quiet (`pmset -g` normal, `pmset` red; `git stash list` normal, `git stash` yellow). Keep normal patterns narrow for that reason. Smart rules still apply: a normal rule never hides an overwrite, an outside-project write or a secret read.

## Ids

Every rule has a stable id: lowercase letters, digits and dashes, in at least two parts joined by dots (`git.push`, `macos.pmset-read`). Ids are unique across the file. Logs, "always allow" entries and statistics refer to them, so a default rule never changes id. The `smart.` prefix is reserved for smart rules.

## Simple rules

```json
{ "id": "git.branch-force-delete", "level": "red", "pattern": "git branch -D", "description": "Deletes a branch even if not merged" }
```

| Key | Required | Meaning |
|---|---|---|
| `id` | yes | Stable id. |
| `level` | yes | `red`, `yellow` or `normal`. |
| `pattern` | yes | What to match, see below. |
| `description` | yes | Shown in the banner and the settings, in plain words. |
| `any_argument` | no | At least one positional argument must match one of these conditions. |
| `every_argument` | no | Every argument must match one of these conditions, and there must be at least one argument. |
| `exact` | no | `true`: no positional argument beyond those the pattern names (bare `yarn` installs; `yarn build` does not). |
| `skip_info_only` | no | `true`: the rule does not apply when the only arguments are info arguments (`python --version`). |

### Patterns

A pattern is a list of elements separated by spaces. Each element lists alternatives separated by `|`. Each alternative is a glob, where `*` matches any run of characters and `?` exactly one.

1. **The first element is the command name.** It is compared with the command's last path component, so `rm` also matches `/bin/rm`. An alternative containing a `/` is compared with the whole word instead (`./*` matches `./build.sh`).
2. **Elements whose alternatives all start with `-` are options.** Each must be found somewhere after the command, in any order. A single-letter option also matches inside a group of short options: `-D` matches `-Df`. Only letters count as a group, so `-D.bak` is not one.
3. **The other elements match the positional arguments**, in order, starting with the first. Positional arguments are the words that do not start with `-`, plus `-` alone and everything after `--`. Options listed for the command in `commands` (see below) take the next word as their value, which is skipped: in `git -C dir push`, the first positional argument is `push`.

An element cannot mix options and positional arguments.

| Pattern | Matches | Does not match |
|---|---|---|
| `git push` | `git push`, `git -C sub push origin main` | `git status` |
| `git branch -D` | `git branch -D old`, `git branch -Df old` | `git branch -d old` |
| `git branch -d\|--delete -f\|--force` | `git branch --delete --force old`, `git branch -df old` | `git branch -d old` |
| `git checkout *` | `git checkout main` | `git checkout` |
| `pip\|pip3 install\|uninstall\|download` | `pip3 install requests` | `pip list` |
| `kaggle * download` | `kaggle datasets download -d x` | `kaggle datasets list` |
| `sed -i*\|--in-place*` | `sed -i.bak s/a/b/ f`, `sed --in-place=.bak …` | `sed s/a/b/ f` |
| `python\|python3\|python3.*` | `python3.12 train.py` | `pythonista` |

Known limit: a single-letter option matches inside a single-dash long option made of letters only, such as `find -delete` for `-d`. No default rule depends on this case.

### Argument conditions

`any_argument` and `every_argument` take a list of conditions. Each one is a glob or, when it starts with `re:`, a regular expression that must match the **whole** argument. Each list entry is one alternative: `|` does not separate alternatives here and is refused outside `re:`.

```json
{ "id": "net.rsync-remote", "level": "red", "pattern": "rsync", "any_argument": ["*:*"], "description": "…" }
{ "id": "macos.osascript-notification", "level": "normal", "pattern": "osascript",
  "every_argument": ["-e", "re:display notification \"[^\"\\\\]*\"( with title \"[^\"\\\\]*\")?…"], "description": "…" }
```

The second rule makes `osascript -e 'display notification "done"'` normal, while `osascript -e 'display notification "a" & (do shell script "…")'` stays red: the regular expression does not allow anything after the quoted text.

## Smart rules

Smart rules are conditions implemented in code. The file sets their level, turns them on or off, and gives some of them parameters. A smart rule unknown to Tocsin is refused.

```json
{ "id": "smart.background", "level": "yellow",
  "description": "…", "parameters": { "launchers": ["setsid", "nohup", "disown", "screen -d*", "tmux new|new-session -d"] } }
```

| Key | Required | Meaning |
|---|---|---|
| `id`, `level`, `description` | yes | As for simple rules. |
| `enabled` | no | `false` turns the rule off (default `true`). |
| `locked` | no | `true`: the rule must stay red and on. |
| `parameters` | no | Lists of strings, by name. Only the names below are accepted. |

| Id | Default | Parameters |
|---|---|---|
| `smart.tool-protection` | red, **locked** | none; uses `protected_paths` |
| `smart.outside-project` | red | none; uses `safe_paths` |
| `smart.overwrite` | red | none |
| `smart.personal-config` | red | none; uses `personal_config_paths` |
| `smart.pipe-to-shell` | red | `downloaders`, `interpreters` (command names) |
| `smart.secret-read` | red | none; uses `secret_paths` and `secret_exceptions` |
| `smart.secret-search` | yellow | `search_commands` (patterns, as for simple rules) |
| `smart.localhost` | normal | `commands` (command names), `hosts` (host names) |
| `smart.background` | yellow | `launchers` (patterns) |
| `smart.unparsed` | yellow | none |
| `smart.dynamic-command` | yellow | none |
| `smart.possible-command` | yellow | none |
| `smart.native-file-operations` | yellow, **off** | none |

`smart.tool-protection` is required, and its `locked` flag cannot be set to `false`. The rule protects Claude Code's settings and hooks and Tocsin itself, so that Claude can never switch off its own watcher. Any rule marked `locked` must be red and enabled.

## Path lists

`safe_paths`, `secret_paths`, `secret_exceptions`, `personal_config_paths` and `protected_paths` share one syntax. Each entry is one of two kinds:

- **A location** starts with `/`, `~`, `$HOME` or `$TMPDIR`. It covers that path and everything below it. `~/.ssh` covers `~/.ssh/config`.
- **A name** starts with anything else. It is compared with the last components of any path: `.env` matches `/any/project/.env`, and `.claude/settings*.json` matches the settings of any project.

`*` matches within one path component, so `~/.claude/projects/*/memory` covers every project's memory folder. `**`, `.` and `..` are refused, and so are empty components. A trailing `/` is ignored.

Paths are compared after resolving symlinks on both sides (SPEC 5.6). `/tmp` therefore also covers `/private/tmp`, and `$TMPDIR` covers both `/var/folders/…` and `/private/var/folders/…`.

| List | Used by |
|---|---|
| `safe_paths` | Writes there are not "outside the project". |
| `secret_paths` | Explicit reads are red; recursive searches whose root contains one are yellow ("may read secrets"). |
| `secret_exceptions` | Names that look like secrets but are not (`.env.example`). |
| `personal_config_paths` | Writes there are red (`smart.personal-config`). |
| `protected_paths` | Writes, moves and deletions there are red and can never be always-allowed. |

## Info arguments

`info_arguments` lists the arguments that only print information (`--version`, `--help`). A rule with `skip_info_only` ignores a command whose arguments are all in this list. Words such as `help` or `version` are left out on purpose: `make help` runs a recipe.

## Commands

`commands` describes how some commands read their arguments, so that patterns find the right positional arguments:

```json
"git": { "options_with_value": ["-C", "-c", "--git-dir", "--work-tree", …] }
```

`options_with_value` lists the options that take the next word as their value. A value attached with `=` (`--prefix=web`) needs no entry. Only options placed before the subcommand matter for patterns, so the lists are short.

## Load modes

The app checks rules files in full before saving them. The hook loads them in a faster mode that skips two checks that only catch hand-editing mistakes: unknown keys, and the syntax of regular expressions. In that mode an invalid regular expression matches nothing. Loading the defaults takes about 3 ms in a release build, and matching a command takes about 20 µs.
