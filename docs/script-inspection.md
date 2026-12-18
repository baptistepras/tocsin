# Script inspection

When a command runs a script, Tocsin reads the script and classifies the commands it executes with the same engine as direct commands (SPEC 5.9 to 5.11). This page explains how it works and documents `Data/script-patterns.json`, the data file that describes each language.

## What happens

1. **Finding the script.** For every simple command, after prefixes such as `sudo` or `nohup` are removed, Tocsin looks for the script it runs:
   - an interpreter followed by a file (`python3 train.py`, `node build.js`, `pwsh -File deploy.ps1`, `java -jar tool.jar`);
   - inline code (`python3 -c "…"`, `node -e '…'`, `deno eval '…'`), or a heredoc or here-string fed to an interpreter (`python3 <<'EOF'`);
   - a runner (`uv run`, `poetry run`, `conda run`, `bundle exec`, …), followed by a file or by another interpreter;
   - a file run directly (`./deploy.sh`, `bin/setup`), or sourced (`source env.sh`, `. ./lib.sh`);
   - a notebook run by `papermill`, `jupyter execute` or `jupyter nbconvert --execute`;
   - a task runner: `make <target>`, `npm`/`yarn`/`pnpm`/`bun run <script>` and their short forms, `just <recipe>` (see [Task runners](#task-runners));
   - a file argument of a command that a `script.*` rule matches (these rules are normal: running a script is no alert by itself, only what it runs is; and unlike other normal rules they never hide another rule matching the same command, such as `perl -i`), when no interpreter entry describes it (`torchrun train.py`, `accelerate launch train.py`). The first file in a known language is read; failing that, the first file, with the generic reader.

   Shell code passed with `bash -c` stays with the shell engine, as before.
2. **Choosing the language.** The interpreter decides first, then the shebang (looking through `env` and its options, as in `#!/usr/bin/env -S python3 -u`), then the file extension. A `.ipynb` file is always read as a notebook. A text file run directly with neither a shebang nor a known extension is read as shell, since that is what the system does with it. Any other file Tocsin cannot place (an unknown shebang such as `#!/usr/bin/env tclsh`, or an unknown extension) goes to the [generic reader](#unknown-languages).
3. **Reading the file.** Files above `max_file_bytes` (1 MB by default, in the `script_inspection` section of [`rules.json`](rules-format.md#script-inspection)) are not read: yellow `smart.script-not-analyzed`, note "too large, not analyzed". A file with a NUL byte or invalid UTF-8 gets the same rule with the note "binary, not analyzable". A missing script file in a known language, or a missing `./program`, gets the same rule with the note "not found, not analyzed": the same command may write it just before running it (`cat > a.py <<EOF … && python3 a.py`).
4. **Extracting commands.**
   - Shell scripts are parsed whole by the shell engine.
   - Other languages go through a generic scanner, driven by the language entry. It drops comments, reads strings with their interpolated parts, and finds the calls listed in `calls`. Each call's argument is rebuilt as a shell command line.
5. **Classifying.** Every rebuilt command goes through the full engine: rules, paths, secrets, protection, always-allow. Culprits start with the file and line: `train.py:42 rm`. In culprits a script keeps the name the command gave it, and a file reached through an import is shown relative to the working directory (`lib/tools.py`), or as `~/…`.
6. **Following imports.** Local imports and sourced files are followed `import_depth` levels deep, one by default. A script that runs another script also counts as a level. A culprit two levels down reads `run.sh:1 ./lib.sh:2 git push`. Every file is read at most once per command, so an import loop (`a.py` imports `b.py`, which imports `a.py`) ends at once, even with no limit at all. Scripts run by scripts more than four shells deep are not followed: yellow, "nested too deeply, not analyzed".
7. **Budgets.** Reading stops at the first per-command budget reached: time (100 ms), total size (16 MB) or file count (200), 0 meaning unlimited. The command is then yellow `smart.script-not-analyzed`, "not fully analyzed", naming the file where reading stopped, once per command. The clock is read before each file, every 4096 tokens while code is scanned and its calls extracted, and every 64 commands of a shell script, calls found in code, or strings tried by the generic reader. A shell script is parsed whole before its commands are classified, so a 1 MB shell script can take about 20 ms more than the time budget. With a time budget, the same command may be read in full on an idle Mac and not on a busy one; the worst case is one more yellow alert. Task files (a Makefile, package.json, a justfile) count against the budgets, but are read again by each command that runs them. Measured in a release build on an idle Apple M5 (December 18, 2026, [performance.md](performance.md)): a typical script of a few KB takes 0.2 to 4 ms; ordinary Python reads at about 5 MB per second, so the 100 ms budget covers about 500 KB, and a file at the 1 MB cap would need about 190 ms. With the defaults, the 1 MB stress files of `make bench` stop at 102 to 104 ms, and the shell one at about 122 ms, all yellow.

## Notebooks

The notebook's JSON is read cell by cell; markdown cells are skipped. Culprits name the cell (counting every cell from 1) and the line inside it: `analysis.ipynb cell 4:2 rm`.

- Code cells are read in the kernel's language (`metadata.kernelspec.language`, else `metadata.language_info.name`, else Python). A kernel Tocsin does not know gets the generic reader.
- Shell lines run with the shell engine: `!cmd`, `files = !cmd`, `%system cmd`, `%sx cmd`. Package magics are commands too: `%pip install x` is classified as `pip install x`.
- Cells that start with `%%bash`, `%%sh`, `%%zsh` or `%%script bash` are shell scripts. Cells that start with `%%time` or `%%capture` stay in the kernel language. Other cell magics (`%%javascript`, `%%writefile`, `%%html`) are skipped.
- `jupyter nbconvert` only runs a notebook with `--execute`; without it nothing is read.

## Task runners

The project file is found as the tool finds it: make looks in the working directory (or `-C dir`, or `-f file`); npm, yarn, pnpm, bun and just also look in parent folders. Each recipe line is classified with the shell engine, from the folder the tool runs it in. Culprits point at the project file: `Makefile:12 rm`, `package.json:7 git push`, `justfile:15 git push`.

- **make.** Without a target, the default goal runs (`.DEFAULT_GOAL`, else the first ordinary target). Prerequisites run first, transitively, up to 100 targets. Pattern rules (`%.o: %.c`) apply when no explicit rule has a recipe. Variables are expanded as make does: `NAME=value` arguments win, `$(shell cmd)` becomes the command substitution `$(cmd)`, automatic variables (`$@`, `$<`, `$^`, `$*`) take the target's values, and a variable the makefile does not define reaches the shell as `${NAME}` (it may come from the environment, as `$(HOME)` does). Other functions (`$(wildcard …)`) are runtime values. `$(shell …)` in an immediate assignment (`:=`, `!=`) runs while the file is read and is classified too. `include` is followed one level. Conditionals are not evaluated: both branches count. `-n`, `-q` and `--dry-run` run nothing.
- **package.json.** `npm run x` and its aliases, `npm test`, `npm start`, `npm stop`, `npm restart`, `yarn x`, `yarn run x`, `pnpm x`, `pnpm run x`, `bun run x` and `bun x`. The `prex` and `postx` scripts run around `x` for npm, yarn and bun, as those tools do. A name that is not a script is left to the other detection, so `bun run file.ts` still reads the file. Options may come before the subcommand: `npm --prefix web run build`.
- **just.** Without a recipe, the first one runs (or the one marked `[default]`). Dependencies run first. Arguments fill the recipe's parameters, and leftover arguments name more recipes. `{{name}}` takes literal variables and arguments; anything else is a runtime value. Backtick variables (`` version := `git describe` ``) run when the justfile loads, and are classified. A recipe that starts with `#!` is a script in that language, with justfile line numbers. `import` is followed one level. `--list`, `--dry-run` and the other inspection options run nothing.

## Unknown languages

When Tocsin does not know a file's language, it cannot tell which calls run commands. The generic reader therefore looks at every string literal (`"…"`, `'…'`, `` `…` ``) holding a space. A string that the engine would classify red as a command is reported as yellow `smart.possible-command`, note "possible command", with its line and the would-be culprit: `./tool:3 git push`. This is lower confidence and never blocking.

## Native file operations

Scripts also delete and move files with the language's own functions: `shutil.rmtree`, `os.remove`, `fs.rmSync`, `FileUtils.rm_rf`, `std::fs::remove_dir_all`, … These calls are listed per language in `native_file_operations`. They are reported as yellow `smart.native-file-operations`, with the call as culprit (`clean.py:3 shutil.rmtree`). The rule is **off by default**, because such calls are routine in build scripts; turn it on in the rules settings to see them.

## Runtime values

Commands are often built at runtime. Tocsin keeps the parts it can read:

| Source | Rebuilt command | Result |
| --- | --- | --- |
| `os.system(f"rm -rf {path}")` | `rm -rf $DYNAMIC` | red `fs.rm`: the command name is known |
| `subprocess.run(["git", "push", branch])` | `git push "$DYNAMIC"` | red `git.push` |
| `os.system(cmd)` | (none) | yellow `smart.dynamic-command`, note "dynamic command, not analyzable" |
| `` run(`$tool --now`) `` (Julia) | (none) | yellow `smart.dynamic-command` |

A command is reported as dynamic only when its name itself is unknown. This is the same reading as `rm -rf "$DIR"` typed in a shell (SPEC 5.9, amended).

## Limits

Script inspection is static analysis. It does not see:

- commands whose name is only known at runtime (reported yellow, as above);
- code that is obfuscated, generated, or loaded with `eval` of a runtime string;
- calls through aliases the patterns do not list (`from os import system as s`);
- code more than one level of imports away, and package imports that do not resolve to a file next to the script;
- files above 1 MB, and compiled binaries;
- in makefiles, the result of make functions other than `$(shell …)`, and which branch of a conditional applies.

## Performance

SPEC 5.11 asks for under 10 ms on typical scripts. `make bench` builds the `tocsin-bench` tool in release mode and runs `scripts/bench_inspect.py`, which writes a small project with one script of each kind (Python, shell, JavaScript and Ruby files of about 300 lines, a Makefile, a package.json, a notebook and a justfile), classifies the command that runs each one on the real disk, and fails when a median goes over the budget. On the development Mac, typical scripts take 1 to 7 ms, the shell script being the slowest. The `first` column is what the hook pays, since it is a new process for every call: it includes loading the script patterns, about 3 ms.

The same run times files just under the 1 MB cap: a file full of unclosed calls, one of 20,000 calls, a shell script of 18,000 lines and a file in an unknown language. They have no 10 ms target, but must stay under 2 s, which catches any cost that grows faster than the file. They take between 0.2 and 1.3 s, depending on the load of the machine.

What keeps the cost down:

- one classification asks the disk the same questions many times (each path and its parents); the answers are cached for the length of that classification only, so the cache never serves a stale answer;
- interpreters, runners and task runners are indexed by command name, like the simple rules, so a command is only compared with the entries that can match it;
- the call extractor matches every bracket once, in one pass, so unclosed calls cost linear time;
- paths, globs and command names are compared as UTF-8 bytes where the text allows it.

## The patterns file

`Data/script-patterns.json` is compiled into the app and the hook (run `make embed` after editing it). The tests load it in full check mode, where unknown keys and invalid values are errors with their location, so typos do not go unnoticed.

```json
{
  "version": 1,
  "runners": [ { "command": "uv run", "options_with_value": ["--with", "--python"] } ],
  "task_runners": [ { "command": "make|gmake", "format": "make", "files": ["GNUmakefile", "makefile", "Makefile"], … } ],
  "script_rules": ["script.*"],
  "runner_rules": ["run.make", "run.just", "run.npm-script", "run.yarn-script"],
  "languages": [ { "id": "python", "name": "Python", "extensions": [".py"], "shebangs": ["python3"], "interpreters": [ … ], … } ]
}
```

`script_rules` lists rule ids (globs) whose commands get a file argument inspected when no interpreter entry matches. `runner_rules` lists the rules of the task runners whose tasks are read. The rules in both lists are normal, since what they run is inspected, and unlike other normal rules they never hide another rule matching the same command (`yarn install` stays red although `yarn *` is normal).

### Interpreters and runners

| Key | Meaning |
| --- | --- |
| `command` | The command, as in rules: `\|` separates alternatives, `*` is a glob, a second word is a subcommand (`deno run`). |
| `options_with_value` | Options that take the next word as their value. |
| `inline_options` | Options whose value is code (`-c`, `-e`). |
| `inline_positional` | The first positional argument is code (`deno eval`). |
| `script_options` | Options whose value is the script (`-File`, `-jar`, `-f`). |
| `stop_options` | Options after which there is nothing to inspect (`python -m`). |
| `required_options` | The command runs code only with one of these options (`jupyter nbconvert --execute`). |

Runners only use `command` and `options_with_value`. The first positional argument after a runner is either a file (the script) or a command to look at again (`uv run python x.py`).

### Task runners

| Key | Meaning |
| --- | --- |
| `command` | The tool and its subcommand words, as above (`npm run\|run-script`). Options may come before the subcommand. |
| `format` | How the project file is read: `make`, `package-scripts` or `just`. |
| `files` | File names to look for, in order. |
| `search_parents` | Also look in parent folders. |
| `file_options`, `directory_options` | Options naming the file, or the folder to run in. |
| `options_with_value` | Other options that take a value. |
| `no_run_options` | Options with which nothing runs (`-n`, `--list`); short ones also count inside groups (`-sn`). |
| `task` | The task the command itself names (`npm test` runs the `test` script). Otherwise positional arguments name tasks. |
| `default_task` | Without a task argument, the file's default task runs. |
| `all_positionals` | Every positional argument is a task (make); otherwise the first one is, and the rest are its arguments. |
| `pre_post` | Also run the `pre…` and `post…` scripts. |
| `ignored_tasks` | Words that are the tool's own commands, never tasks (`bun test`, `yarn add`). |

### Languages

| Key | Meaning |
| --- | --- |
| `id`, `name` | A lowercase id (letters, digits, dashes) and a display name. |
| `kind` | `shell` for languages the shell engine reads; `notebook` for Jupyter notebooks; `generic` for the reader of unknown languages (at most one); `code` (the default) otherwise. |
| `extensions` | File extensions with their dot, compared without case. |
| `shebangs` | Interpreter names in a shebang, globs allowed (`python3.*`). |
| `interpreters` | As above. |
| `line_comments`, `block_comments` | Comment markers: `["#"]`, `[["/*", "*/"]]`. |
| `strings` | String syntaxes, see below. |
| `lists` | List literals as `[opener, closer]`: `["[", "]"]`, `["c(", ")"]`, `["new String[] {", "}"]`. A bare `(` counts as a list only when it holds a comma. |
| `wrappers` | Calls that only wrap their first argument: `Path("…")`, `URL(fileURLWithPath: "…")`. |
| `null_values` | Words that mean "no value" in arguments: `None`, `nil`, `NULL`. |
| `calls` | Calls that run commands, see below. |
| `imports` | Import and source statements, see below. |
| `native_file_operations` | File-deleting or moving calls, for the smart rule of phase 3.2. |
| `calls_without_parentheses` | Calls may omit parentheses (`system "ls"` in Ruby). Arguments then end at the end of the line, `;`, `}`, or a word such as `if` or `do`. |
| `bare_words_are_strings` | A bare word in arguments is text and `-Name` is a parameter name (PowerShell). |
| `identifier_characters` | Characters allowed in names besides letters, digits, `_` and `$` (`-` for PowerShell's `Invoke-Expression`). |
| `notebook` | For the notebook kind: `default_language`, and the magics that run shell code: `shell_cell_magics`, `code_cell_magics` (cells that stay in the kernel language), `shell_line_magics` (`!`, `%system`) and `command_line_magics` (`%pip`, read as `pip`). |

### Strings

| Key | Meaning |
| --- | --- |
| `open`, `close` | Markers; `close` defaults to `open`. |
| `escape` | The escape character, usually `\`. |
| `prefixes` | Prefixes glued to the opener (`r`, `f`, `b`), matched in any case. `""` means none. |
| `interpolation` | Markers that start a runtime value inside the string: `{`, `${`, `#{`, `\(`, or a sigil such as `$` or `@` followed by a name or a bracket. With `{`, `{{` is a literal brace. |
| `interpolating_prefixes` | When set, only these prefixes interpolate (Python's `f`). |
| `multiline` | The string may span lines; otherwise a newline ends it. |
| `executes` | The string is itself a command that runs: backticks, Perl's `qx(…)`, Ruby's `%x(…)`, zx and Bun's `` $`…` ``. |

### Calls

| Key | Meaning |
| --- | --- |
| `names` | Full names as written in code: `subprocess.run`, `Command::new`, `Runtime.getRuntime().exec`. `::` and `->` are read as `.`. |
| `any_receiver` | Also match the last part of the name on any receiver (`cp.exec`, `child.execSync`). |
| `shape` | How the arguments form a command, see below. |
| `argument` | Index of the first argument that matters (default 0): `os.spawnl(mode, path, …)` uses 1. |
| `assignment` | The name is assigned, not called: `task.arguments = […]` in Swift. |
| `labels` | Labeled arguments that count as positional (`args=` in Python). Other labeled arguments are ignored. |
| `chained` | Methods chained after the call that add arguments: Rust's `.arg()` and `.args()`. |

| Shape | The command is |
| --- | --- |
| `command` | A shell command line (`os.system("…")`). A list is read as argv. |
| `argv` | A list of words. A single string is a command line, and several arguments are the program followed by its arguments (`exec.Command("git", "push")`). |
| `program_args` | The program, then its arguments, lists flattened (`spawn("rm", ["-rf", x])`). |
| `program` | Only the program (Swift's `executableURL`). |
| `shell_arguments` | A list where the element after a `-c`-style option is a command line (Swift's `arguments = ["-c", "…"]`). |

### Imports

| Key | Meaning |
| --- | --- |
| `keyword` | The word that starts the statement: `import`, `require`, `source`. An optional `(` may follow. |
| `kind` | `path` for a file path in a string, resolved from the script's folder; `module` for a dotted name (`lib.tools`), where leading dots go up one folder each. |
| `separator` | What separates module parts (`.` in Python). |
| `candidates` | Templates for the file, with `{}` replaced by the path or module path: `["{}.py", "{}/__init__.py"]`, `["{}", "{}.js", "{}.ts", "{}/index.js"]`. |

## Adding a language

Add an entry to `languages`, run `make embed`, and add a case to `languageCases` in `Tests/TocsinCoreTests/ScriptInspectionTests.swift`. Each case gives a literal red command, a dynamic one and commented-out calls; the tests check all three. No Swift code is needed unless the language has a string or call syntax the scanner cannot describe.
