import Foundation

/// The smart rules the classifier implements, with the parameters each one accepts.
public enum SmartRuleCatalog {
    /// How the values of a parameter are checked.
    public enum ParameterKind: Sendable {
        /// Command names, such as `curl`.
        case commandNames
        /// Simple-rule patterns, such as `tmux new|new-session -d`.
        case patterns
        /// Free text, such as host names.
        case values
    }

    public struct Definition: Sendable {
        public let id: String
        public let locked: Bool
        public let parameters: [String: ParameterKind]
    }

    public static let toolProtection: String = "smart.tool-protection"
    public static let outsideProject: String = "smart.outside-project"
    public static let overwrite: String = "smart.overwrite"
    public static let personalConfig: String = "smart.personal-config"
    public static let pipeToShell: String = "smart.pipe-to-shell"
    public static let secretRead: String = "smart.secret-read"
    public static let secretSearch: String = "smart.secret-search"
    public static let localhost: String = "smart.localhost"
    public static let background: String = "smart.background"
    public static let unparsed: String = "smart.unparsed"
    public static let dynamicCommand: String = "smart.dynamic-command"
    public static let scriptNotAnalyzed: String = "smart.script-not-analyzed"
    public static let possibleCommand: String = "smart.possible-command"
    public static let nativeFileOperations: String = "smart.native-file-operations"

    public static let definitions: [Definition] = [
        Definition(id: toolProtection, locked: true, parameters: [:]),
        Definition(id: outsideProject, locked: false, parameters: [:]),
        Definition(id: overwrite, locked: false, parameters: [:]),
        Definition(id: personalConfig, locked: false, parameters: [:]),
        Definition(id: pipeToShell, locked: false, parameters: ["downloaders": .commandNames, "interpreters": .commandNames]),
        Definition(id: secretRead, locked: false, parameters: ["ignored_commands": .commandNames]),
        Definition(id: secretSearch, locked: false, parameters: ["search_commands": .patterns]),
        Definition(id: localhost, locked: false, parameters: ["commands": .commandNames, "hosts": .values]),
        Definition(id: background, locked: false, parameters: ["launchers": .patterns]),
        Definition(id: unparsed, locked: false, parameters: [:]),
        Definition(id: dynamicCommand, locked: false, parameters: [:]),
        Definition(id: scriptNotAnalyzed, locked: false, parameters: [:]),
        Definition(id: possibleCommand, locked: false, parameters: [:]),
        Definition(id: nativeFileOperations, locked: false, parameters: [:]),
    ]

    /// The definition for an id, if the classifier knows it.
    public static func definition(for id: String) -> Definition? {
        definitions.first { $0.id == id }
    }
}
