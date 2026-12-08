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

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, level, pattern, description, exact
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

/// How a command's arguments are read: which options take the next word as their value.
public struct CommandSyntax: Codable, Sendable, Equatable {
    public var optionsWithValue: [String]?

    enum CodingKeys: String, CodingKey, CaseIterable {
        case optionsWithValue = "options_with_value"
    }
}
