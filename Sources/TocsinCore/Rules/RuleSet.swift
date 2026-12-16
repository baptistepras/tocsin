import Foundation

/// The content of a rules file, as stored on disk (see docs/rules-format.md).
public struct RuleSet: Codable, Sendable, Equatable {
    public static let currentVersion: Int = 1

    public var version: Int
    public var simpleRules: [SimpleRule]
    public var smartRules: [SmartRule]
    public var safePaths: [String]
    public var secretPaths: [String]
    public var secretExceptions: [String]
    public var personalConfigPaths: [String]
    public var protectedPaths: [String]
    public var infoArguments: [String]
    public var commands: [String: CommandSyntax]
    /// How much of the scripts behind a command is read; nil for the defaults.
    public var scriptInspection: ScriptInspectionLimits?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version
        case simpleRules = "simple_rules"
        case smartRules = "smart_rules"
        case safePaths = "safe_paths"
        case secretPaths = "secret_paths"
        case secretExceptions = "secret_exceptions"
        case personalConfigPaths = "personal_config_paths"
        case protectedPaths = "protected_paths"
        case infoArguments = "info_arguments"
        case commands
        case scriptInspection = "script_inspection"
    }
}

/// A rule matched on a command name plus optional subcommands, options and argument conditions.
public struct SimpleRule: Codable, Sendable, Equatable {
    public var id: String
    public var level: Level
    public var pattern: String
    public var description: String
    /// At least one positional argument must match one of these.
    public var anyArgument: [String]?
    /// Every argument must match one of these, and there must be at least one.
    public var everyArgument: [String]?
    /// No positional argument beyond those the pattern names.
    public var exact: Bool?
    /// The rule does not apply when the only arguments are info arguments such as `--version`.
    public var skipInfoOnly: Bool?
    /// Only in Tocsin's built-in rules (`Data/locked-rules.json`): red, never always allowed, and confirmed before allowing.
    public var locked: Bool?
    /// The warning shown before allowing a call that matches this locked rule.
    public var warning: ProtectionWarning?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, level, pattern, description, exact, locked, warning
        case anyArgument = "any_argument"
        case everyArgument = "every_argument"
        case skipInfoOnly = "skip_info_only"
    }
}

/// A condition implemented in code; the file only sets its level, whether it is on, and its parameters.
public struct SmartRule: Codable, Sendable, Equatable {
    public var id: String
    public var level: Level
    public var description: String
    public var enabled: Bool?
    public var locked: Bool?
    public var parameters: [String: [String]]?

    /// Whether the rule runs (rules are on unless `enabled` is false).
    public var isEnabled: Bool { enabled ?? true }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, level, description, enabled, locked, parameters
    }
}

/// How a command reads its arguments, and what it does with them (see docs/rules-format.md, "Commands").
public struct CommandSyntax: Codable, Sendable, Equatable {
    /// Options that take the next word as their value.
    public var optionsWithValue: [String]?
    /// Set when the command runs another command given in its arguments (`sudo`, `env`, `xargs`, …).
    public var prefix: PrefixSyntax?
    /// Arguments the command writes, moves or deletes (`positionals`, `last_positional`, `option:-o`, …).
    public var writes: [String]?
    /// The command only writes when one of these options is present (`sed -i`).
    public var writesWith: [String]?
    /// Options that carry the script, so the first positional is a file too (`sed -e`).
    public var scriptOptions: [String]?
    /// Arguments that replace an existing file (`cp` and `mv` destinations, `tee` files).
    public var overwrites: [String]?
    /// Options that prevent the overwrite (`cp -n`, `tee -a`).
    public var overwriteUnless: [String]?
    /// When the overwrite target is a directory, the files land inside it under their own names.
    public var intoDirectory: Bool?
    /// Options that start a command running until `;` or `+` (`find -exec`).
    public var execOptions: [String]?
    /// For search and listing commands: where the search starts.
    public var search: SearchSyntax?
    /// Option naming a module run as a command (`python -m pip`).
    public var moduleOption: String?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case prefix, writes, overwrites, search
        case optionsWithValue = "options_with_value"
        case writesWith = "writes_with"
        case scriptOptions = "script_options"
        case overwriteUnless = "overwrite_unless"
        case intoDirectory = "into_directory"
        case execOptions = "exec_options"
        case moduleOption = "module_option"
    }

    /// The argument specs accepted in `writes` and `overwrites`.
    public static func isValidTargetSpec(_ spec: String) -> Bool {
        if ["positionals", "last_positional", "positionals_after_first", "files_after_script"].contains(spec) { return true }
        if spec.hasPrefix("option:") { return CommandPattern.isOption(String(spec.dropFirst(7))) }
        if spec.hasPrefix("assignment:") { return spec.count > 11 }
        return false
    }
}

/// A command that runs the command written after its own options.
public struct PrefixSyntax: Codable, Sendable, Equatable {
    /// `sudo` (recorded in the log) or `background`.
    public var marks: [String]?
    /// Positionals to skip before the command (`timeout 10 cmd`).
    public var skipPositionals: Int?
    /// `NAME=value` words before the command are skipped (`env`).
    public var skipsAssignments: Bool?
    /// With one of these options, nothing runs (`command -v rm` only prints a path).
    public var inertOptions: [String]?
    /// The rest is one shell string, joined with spaces (`watch 'ls -l'`).
    public var runsString: Bool?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case marks
        case skipPositionals = "skip_positionals"
        case skipsAssignments = "skips_assignments"
        case inertOptions = "inert_options"
        case runsString = "runs_string"
    }

    public static let knownMarks: Set<String> = ["sudo", "background"]
}

/// Where a search or listing command starts.
public struct SearchSyntax: Codable, Sendable, Equatable {
    /// `positionals`: every positional is a root; `after_pattern`: the first positional is the pattern;
    /// `before_expression`: the positionals before the first `-…`, `(` or `!` (`find`).
    public var roots: String
    /// Options after which every positional is a root (`grep -e PATTERN`, `rg --files`).
    public var patternOptions: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case roots
        case patternOptions = "pattern_options"
    }

    public static let knownRoots: Set<String> = ["positionals", "after_pattern", "before_expression"]
}
