# Rules file format

Tocsin's rules are data. The defaults live in [`Data/rules.json`](../Data/rules.json), are compiled into the app and the hook (`make embed`), and are the starting point of your own copy in `~/Library/Application Support/Tocsin/rules.json`. This page describes that file. The Rules page of the main window edits it for you; you only need this page to edit it by hand or to contribute default rules.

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
  "commands": { … },
  "script_inspection": { … }
}
```

Every key is required, except `script_inspection`. Unknown keys are refused, so a typo such as `"levl"` is reported instead of silently ignored.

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
| `smart.secret-read` | red | `ignored_commands` (command names whose arguments are not reads: `cd`, `echo`, `test`, …); uses `secret_paths` and `secret_exceptions` |
| `smart.secret-search` | yellow | `search_commands` (patterns, as for simple rules) |
| `smart.localhost` | normal | `commands` (command names), `hosts` (host names) |
| `smart.background` | yellow | `launchers` (patterns) |
| `smart.unparsed` | yellow | none |
| `smart.dynamic-command` | yellow | none |
| `smart.script-not-analyzed` | yellow | none |
| `smart.possible-command` | yellow | none |
| `smart.native-file-operations` | yellow, **off** | none |

`smart.tool-protection` is required, and its `locked` flag cannot be set to `false`. The rule protects Claude Code's settings and hooks and Tocsin itself, so that Claude can never switch off its own watcher. Any rule marked `locked` must be red and enabled.

**Built-in locked rules.** `Data/locked-rules.json` holds simple rules that Tocsin always adds to the rules file it loads: stopping Tocsin, lasting changes to the Mac or its disks, and persistence (see SPEC 5.4). The classifier also gives `locked.stop-tocsin` to `kill` with Tocsin's process id or group, or `-1`: it asks the system whether the id is Tocsin's when it sees such a command. They are red and locked, carry a `warning` (`stops-tocsin`, `permanent` or `persistence`) shown before allowing, and a normal rule never hides them. A rules file cannot define them: the `locked.` id prefix is reserved, and a simple rule in `rules.json` with `locked` or `warning` is refused.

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

`commands` describes how commands read their arguments and what they do with them. Patterns use it to find the right positional arguments, and smart rules use it to find the files a command writes or searches. Entries are keyed by command name. Every field is optional.

```json
"git": { "options_with_value": ["-C", "-c", "--git-dir", "--work-tree", …] },
"cp": { "options_with_value": ["-t", "--target-directory"], "writes": ["last_positional", "option:-t"],
        "overwrites": ["last_positional"], "overwrite_unless": ["-n", "--no-clobber", "-i"], "into_directory": true },
"sudo": { "options_with_value": ["-u", "-g", …], "prefix": { "marks": ["sudo"] } }
```

| Field | Meaning |
|---|---|
| `options_with_value` | Options that take the next word as their value. A value attached with `=` (`--prefix=web`) needs no entry. A listed short option also takes a value at the end of a group (`-xzf archive`). |
| `prefix` | The command runs the command written after its own options (see below). |
| `writes` | The arguments the command writes, moves or deletes. They are checked against `protected_paths`, `personal_config_paths` and the project root. |
| `writes_with` | The command only writes when one of these options is present (`sed -i`). Single letters also match inside groups (`perl -pi`). |
| `script_options` | Options that carry the script. Without one of them, the first positional argument is the script, not a file (`sed '/x/d' file`). |
| `overwrites` | The arguments that replace an existing file (`smart.overwrite`). |
| `overwrite_unless` | Options that prevent the overwrite (`cp -n`, `tee -a`). |
| `into_directory` | When the overwrite target is a folder, each source lands inside it under its own name, and that file is checked (`cp a.txt out/`). |
| `exec_options` | Options that start a command running until `;` or `+` (`find -exec rm {} \;`). That command is classified too. |
| `search` | For search and listing commands: where they start (see below). |
| `module_option` | Option naming a module run as a command: `python -m pip install x` is also classified as `pip install x`. |

**Argument specs** for `writes` and `overwrites`:

| Spec | Designates |
|---|---|
| `positionals` | every positional argument |
| `last_positional` | the last one, when there are at least two (`cp a b`) |
| `positionals_after_first` | all but the first (`chmod 644 file`) |
| `files_after_script` | all, except the first when it is the script (`sed`, `perl`) |
| `option:-o` | the value of an option, given as the next word or after `=` for long options |
| `assignment:of` | the value of a `key=value` argument (`dd of=file`) |

**`prefix`** makes the command transparent. The rules match the prefix itself (`caffeinate` is red), then the command after it:

| Field | Meaning |
|---|---|
| `marks` | `sudo` (recorded in the log) or `background` (`nohup`, `setsid`). |
| `skip_positionals` | Positional arguments to skip before the command (`timeout 10 cmd`). |
| `skips_assignments` | `NAME=value` words before the command are skipped (`env A=1 cmd`). |
| `inert_options` | With one of these options nothing runs (`command -v rm` only prints a path). |
| `runs_string` | The rest is one shell command line (`watch 'git status'`). |

**`search`** tells `smart.secret-search` where a search starts. When no root is given, the search starts in the working directory.

| `roots` | Roots |
|---|---|
| `positionals` | every positional argument (`ls -R dir`, `tree dir`) |
| `after_pattern` | all but the first, which is the pattern (`grep -r x dir`); with an option from `pattern_options` (`grep -e x dir`, `rg --files dir`), all of them |
| `before_expression` | the positional arguments before the first `-…`, `(` or `!` (`find dir -name x`) |

The pattern of a search is never taken for a path: `grep id_rsa notes.txt` does not read `id_rsa`.

## Script inspection

How much of the scripts behind a command is read ([script inspection](script-inspection.md)). The section, and each of its keys, is optional: what is missing keeps its default. Every budget counts per command, and 0 means unlimited. Reading stops at the first budget reached, and the command is then yellow `smart.script-not-analyzed`, "not fully analyzed", never silently normal.

```json
"script_inspection": { "import_depth": 1, "time_budget_ms": 100, "total_bytes": 16777216, "max_files": 200, "max_file_bytes": 1048576 }
```

| Key | Default | Meaning |
| --- | --- | --- |
| `import_depth` | 1 | Levels of imports, sourced files and scripts run by scripts followed past the first script: 0 reads the script alone. A number, or `"unlimited"`. |
| `time_budget_ms` | 100 | Time spent reading, checked between files and every 4096 tokens inside one. |
| `total_bytes` | 16777216 | Bytes read across all files (16 MB). |
| `max_files` | 200 | Files read, imports and task files included. |
| `max_file_bytes` | 1048576 | A larger file is not read: yellow, "too large, not analyzed" (1 MB). With 0, a file is loaded whole, whatever its size. |

## Load modes

The app checks rules files in full before saving them. The hook loads them in a faster mode that skips two checks that only catch hand-editing mistakes: unknown keys, and the syntax of regular expressions. In that mode an invalid regular expression matches nothing. In a release build, loading the defaults takes about 3 ms, matching a command against the simple rules about 20 µs, and a full classification on the real disk (paths resolved, folders listed for searches) about 1 to 4 ms.
