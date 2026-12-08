# Script inspection

When a command runs a script, Tocsin reads the script and classifies the commands it executes with the same engine as direct commands (SPEC 5.9 to 5.11). This page explains how it works and documents `Data/script-patterns.json`, the data file that describes each language.

## What happens

1. **Finding the script.** For every simple command, after prefixes such as `sudo` or `nohup` are removed, Tocsin looks for the script it runs:
   - an interpreter followed by a file (`python3 train.py`, `node build.js`, `pwsh -File deploy.ps1`, `java -jar tool.jar`);
   - inline code (`python3 -c "…"`, `node -e '…'`, `deno eval '…'`), or a heredoc or here-string fed to an interpreter (`python3 <<'EOF'`);
   - a runner (`uv run`, `poetry run`, `conda run`, `bundle exec`, …), followed by a file or by another interpreter;
   - a file run directly (`./deploy.sh`, `bin/setup`), or sourced (`source env.sh`, `. ./lib.sh`).

   Shell code passed with `bash -c` stays with the shell engine, as before.
2. **Choosing the language.** The interpreter decides first, then the shebang (looking through `env` and its options, as in `#!/usr/bin/env -S python3 -u`), then the file extension. A text file run directly with neither is read as shell, since that is what the system does with it.
3. **Reading the file.** Files above `max_file_bytes` (1 MB) are not read: yellow `smart.script-not-analyzed`, note "too large, not analyzed". A file with a NUL byte or invalid UTF-8 gets the same rule with the note "binary, not analyzable". A missing file is ignored: the command itself will fail.
4. **Extracting commands.**
   - Shell scripts are parsed whole by the shell engine.
   - Other languages go through a generic scanner, driven by the language entry. It drops comments, reads strings with their interpolated parts, and finds the calls listed in `calls`. Each call's argument is rebuilt as a shell command line.
5. **Classifying.** Every rebuilt command goes through the full engine: rules, paths, secrets, protection, always-allow. Culprits start with the file and line: `train.py:42 rm`. In culprits a script keeps the name the command gave it, and a file reached through an import is shown relative to the working directory (`lib/tools.py`), or as `~/…`.
6. **Following imports.** Local imports and sourced files are followed one level deep. A script that runs another script also counts as a level. A culprit two levels down reads `run.sh:1 ./lib.sh:2 git push`. At most 50 imports are followed per file.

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
- files above 1 MB, and compiled binaries.

## The patterns file

`Data/script-patterns.json` is compiled into the app and the hook (run `make embed` after editing it). The tests load it in full check mode, where unknown keys and invalid values are errors with their location, so typos do not go unnoticed.

```json
{
  "version": 1,
  "max_file_bytes": 1048576,
  "runners": [ { "command": "uv run", "options_with_value": ["--with", "--python"] } ],
  "languages": [ { "id": "python", "name": "Python", "extensions": [".py"], "shebangs": ["python3"], "interpreters": [ … ], … } ]
}
```

### Interpreters and runners

| Key | Meaning |
| --- | --- |
| `command` | The command, as in rules: `\|` separates alternatives, `*` is a glob, a second word is a subcommand (`deno run`). |
| `options_with_value` | Options that take the next word as their value. |
| `inline_options` | Options whose value is code (`-c`, `-e`). |
| `inline_positional` | The first positional argument is code (`deno eval`). |
| `script_options` | Options whose value is the script (`-File`, `-jar`, `-f`). |
| `stop_options` | Options after which there is nothing to inspect (`python -m`). |

Runners only use `command` and `options_with_value`. The first positional argument after a runner is either a file (the script) or a command to look at again (`uv run python x.py`).

### Languages

| Key | Meaning |
| --- | --- |
| `id`, `name` | A lowercase id (letters, digits, dashes) and a display name. |
| `kind` | `shell` for languages the shell engine reads; `code` (the default) otherwise. |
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
