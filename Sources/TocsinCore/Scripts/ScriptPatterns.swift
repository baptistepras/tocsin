import Foundation

/// The contents of `Data/script-patterns.json`: how to find the script behind a command, and how to read each language.
public struct ScriptPatternSet: Codable, Sendable, Equatable {
    public var version: Int
    /// Files above this size are not read ("too large, not analyzed").
    public var maxFileBytes: Int
    /// Commands that run another command or a file (`uv run`, `bundle exec`).
    public var runners: [InterpreterSyntax]
    /// Commands that run tasks from a project file: Makefile targets, package.json scripts, justfile recipes.
    public var taskRunners: [TaskRunnerSyntax]?
    /// Rule ids (globs) of commands whose file argument is inspected when no interpreter matches (`torchrun train.py`).
    public var scriptRules: [String]?
    /// Rule ids (globs) of task runners whose tasks are inspected (`make`, `npm run`). Like `script_rules`, these
    /// rules are normal and never hide another rule on the same command.
    public var runnerRules: [String]?
    public var languages: [LanguageSyntax]

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, runners, languages
        case maxFileBytes = "max_file_bytes"
        case taskRunners = "task_runners"
        case scriptRules = "script_rules"
        case runnerRules = "runner_rules"
    }
}

/// A command that runs tasks defined in a project file.
public struct TaskRunnerSyntax: Codable, Sendable, Equatable {
    /// How the project file is read.
    public enum Format: String, Codable, Sendable, CaseIterable {
        case make
        case packageScripts = "package-scripts"
        case just
    }

    /// The name and any subcommand words, as for interpreters (`npm run`).
    public var command: String
    public var format: Format
    /// File names to look for, in order.
    public var files: [String]
    /// Look for the file in parent folders too, as npm and just do.
    public var searchParents: Bool?
    /// Options naming the file.
    public var fileOptions: [String]?
    /// Options naming the folder to run in.
    public var directoryOptions: [String]?
    public var optionsWithValue: [String]?
    /// Options with which nothing runs (`make -n`, `just --list`).
    public var noRunOptions: [String]?
    /// The task, when the command names it (`npm test` runs the `test` script); otherwise positional arguments name tasks.
    public var task: String?
    /// Without a task argument, the file's default task runs (make, just).
    public var defaultTask: Bool?
    /// Every positional argument is a task (make); otherwise only the first, the rest being its arguments.
    public var allPositionals: Bool?
    /// Also run the `pre…` and `post…` scripts of a package.json script.
    public var prePost: Bool?
    /// Arguments that are the tool's own commands, never tasks (`bun test`).
    public var ignoredTasks: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case command, format, files, task
        case searchParents = "search_parents"
        case fileOptions = "file_options"
        case directoryOptions = "directory_options"
        case optionsWithValue = "options_with_value"
        case noRunOptions = "no_run_options"
        case defaultTask = "default_task"
        case allPositionals = "all_positionals"
        case prePost = "pre_post"
        case ignoredTasks = "ignored_tasks"
    }
}

/// A command that runs code: an interpreter such as `python3`, or a runner such as `uv run`.
public struct InterpreterSyntax: Codable, Sendable, Equatable {
    /// The name (a glob, alternatives with `|`) and any subcommand words, such as `deno run`.
    public var command: String
    public var optionsWithValue: [String]?
    /// Options whose value is code, such as `-c` for Python.
    public var inlineOptions: [String]?
    /// The first positional argument is code (`deno eval '…'`).
    public var inlinePositional: Bool?
    /// Options whose value is the script (`-File` for PowerShell, `-jar` for Java).
    public var scriptOptions: [String]?
    /// Options after which there is no script to read (`python -m`).
    public var stopOptions: [String]?
    /// The command runs code only with one of these options (`jupyter nbconvert --execute`).
    public var requiredOptions: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case command
        case requiredOptions = "required_options"
        case optionsWithValue = "options_with_value"
        case inlineOptions = "inline_options"
        case inlinePositional = "inline_positional"
        case scriptOptions = "script_options"
        case stopOptions = "stop_options"
    }
}

/// How a language is detected and read.
public struct LanguageSyntax: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Read by the shell engine itself.
        case shell
        /// Read with the generic scanner and call patterns.
        case code
        /// A Jupyter notebook: code cells in the kernel's language, shell magics.
        case notebook
        /// An unknown language: string literals that look like risky commands ("possible command").
        case generic
    }

    public var id: String
    public var name: String
    public var kind: Kind?
    /// File extensions with their dot, such as `.py`.
    public var extensions: [String]
    /// Interpreter names on a `#!` line (globs).
    public var shebangs: [String]
    public var interpreters: [InterpreterSyntax]
    public var lineComments: [String]?
    /// Pairs of opening and closing markers.
    public var blockComments: [[String]]?
    public var strings: [StringSyntax]?
    /// Pairs of opening and closing markers of list literals, such as `["[", "]"]` or `["c(", ")"]`.
    public var lists: [[String]]?
    /// Calls that only wrap their argument, such as `URL(fileURLWithPath: "…")` or `Path("…")`.
    public var wrappers: [String]?
    public var nullValues: [String]?
    public var calls: [CallSyntax]?
    public var imports: [ImportSyntax]?
    /// Functions that delete or move files, for the native file operations smart rule.
    public var nativeFileOperations: [String]?
    /// Calls may omit their parentheses (`system "ls"` in Ruby).
    public var callsWithoutParentheses: Bool?
    /// Unquoted words after such a call are strings (PowerShell).
    public var bareWordsAreStrings: Bool?
    /// Characters allowed inside identifiers besides letters, digits, `_` and `$` (`-` in PowerShell).
    public var identifierCharacters: String?
    /// How notebook cells run commands, for the notebook kind.
    public var notebook: NotebookSyntax?

    /// `code` unless the file says otherwise.
    public var resolvedKind: Kind { kind ?? .code }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, name, kind, extensions, shebangs, interpreters, strings, lists, wrappers, calls, imports, notebook
        case lineComments = "line_comments"
        case blockComments = "block_comments"
        case nullValues = "null_values"
        case nativeFileOperations = "native_file_operations"
        case callsWithoutParentheses = "calls_without_parentheses"
        case bareWordsAreStrings = "bare_words_are_strings"
        case identifierCharacters = "identifier_characters"
    }
}

/// Jupyter magics that run shell commands.
public struct NotebookSyntax: Codable, Sendable, Equatable {
    /// The kernel language when the notebook does not say.
    public var defaultLanguage: String
    /// First lines of cells that are shell scripts (`%%bash`, `%%script sh`).
    public var shellCellMagics: [String]
    /// First lines of cells that stay in the kernel language (`%%time`).
    public var codeCellMagics: [String]
    /// Line prefixes followed by a shell command (`!`, `%system`).
    public var shellLineMagics: [String]
    /// Line magics that are commands themselves, without the `%` (`%pip install x`).
    public var commandLineMagics: [String]

    enum CodingKeys: String, CodingKey, CaseIterable {
        case defaultLanguage = "default_language"
        case shellCellMagics = "shell_cell_magics"
        case codeCellMagics = "code_cell_magics"
        case shellLineMagics = "shell_line_magics"
        case commandLineMagics = "command_line_magics"
    }
}

/// One kind of string literal.
public struct StringSyntax: Codable, Sendable, Equatable {
    public var open: String
    /// Defaults to `open`.
    public var close: String?
    /// The escape character, if any.
    public var escape: String?
    /// Text allowed right before `open` (`f` in Python); when given, one of them must be there (`""` for none).
    public var prefixes: [String]?
    /// Markers starting a runtime value inside the string: `${`, `#{`, `\(`, `{`, or a sigil such as `$`.
    public var interpolation: [String]?
    /// When given, interpolation only happens with these prefixes (Python f-strings).
    public var interpolatingPrefixes: [String]?
    public var multiline: Bool?
    /// The string is itself a command that runs (Ruby and Perl backticks).
    public var executes: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case open, close, escape, prefixes, interpolation, multiline, executes
        case interpolatingPrefixes = "interpolating_prefixes"
    }
}

/// A function or assignment that runs a command.
public struct CallSyntax: Codable, Sendable, Equatable {
    /// How the arguments describe the command.
    public enum Shape: String, Codable, Sendable, CaseIterable {
        /// A shell command line.
        case command
        /// A list of arguments, or a command line when given a single string.
        case argv
        /// The program, then its arguments, given separately or as lists.
        case programArgs = "program_args"
        /// Only the program.
        case program
        /// Arguments of an unknown program: the value after `-c` is a shell command line.
        case shellArguments = "shell_arguments"
    }

    /// Names as written in code (`subprocess.run`, `Command::new`); `::` and `->` count as `.`.
    public var names: [String]
    public var shape: Shape
    /// Index of the first argument that matters.
    public var argument: Int?
    /// Also match the last part of the name on any receiver (`cp.execSync` for `execSync`).
    public var anyReceiver: Bool?
    /// An assignment (`task.arguments = […]`) rather than a call.
    public var assignment: Bool?
    /// Named arguments that are part of the command (`args` for R's `system2`).
    public var labels: [String]?
    /// Chained methods whose arguments add to the command (`.arg("-rf")` in Rust).
    public var chained: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case names, shape, argument, assignment, labels, chained
        case anyReceiver = "any_receiver"
    }
}

/// A statement that loads another file of the same language.
public struct ImportSyntax: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// A file path in a string, relative to the importing file.
        case path
        /// A module name (`pkg.mod`, with leading dots going up from the importing file).
        case module
    }

    public var keyword: String
    public var kind: Kind
    /// Separator between module name parts.
    public var separator: String?
    /// File names to try, with `{}` standing for the name.
    public var candidates: [String]
}
