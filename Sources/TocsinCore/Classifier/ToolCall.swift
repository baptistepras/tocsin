import Foundation

/// A Claude Code tool call, reduced to what classification needs.
public enum ToolCall: Sendable, Equatable {
    case bash(command: String, runInBackground: Bool)
    /// `Write`, `Edit`, `MultiEdit` and `NotebookEdit` (whose path is `notebook_path`).
    case fileEdit(tool: String, path: String)
    case read(path: String)
    /// `Grep` and `Glob`, kept for versions of Claude Code that still have them.
    case search(tool: String, path: String?)
    case webFetch(url: String)
    case webSearch(query: String)
    /// Any other tool (`Agent`, `ToolSearch`, MCP tools, …): normal and not journaled.
    case other(tool: String)

    /// What an exact-command "always allow" entry compares: the command for Bash, the tool and its target otherwise.
    public var subject: String {
        switch self {
        case .bash(let command, _): command.trimmingCharacters(in: .whitespacesAndNewlines)
        case .fileEdit(let tool, let path): "\(tool) \(path)"
        case .read(let path): "Read \(path)"
        case .search(let tool, let path): "\(tool) \(path ?? ".")"
        case .webFetch(let url): "WebFetch \(url)"
        case .webSearch(let query): "WebSearch \(query)"
        case .other(let tool): tool
        }
    }

    /// Builds a call from a hook payload's `tool_name` and `tool_input`; nil when a required field is missing.
    public init?(toolName: String, toolInput: [String: Any]) {
        switch toolName {
        case "Bash":
            guard let command = toolInput["command"] as? String else { return nil }
            self = .bash(command: command, runInBackground: toolInput["run_in_background"] as? Bool ?? false)
        case "Write", "Edit", "MultiEdit":
            guard let path = toolInput["file_path"] as? String else { return nil }
            self = .fileEdit(tool: toolName, path: path)
        case "NotebookEdit":
            guard let path = (toolInput["notebook_path"] ?? toolInput["file_path"]) as? String else { return nil }
            self = .fileEdit(tool: toolName, path: path)
        case "Read":
            guard let path = toolInput["file_path"] as? String else { return nil }
            self = .read(path: path)
        case "Grep", "Glob":
            self = .search(tool: toolName, path: toolInput["path"] as? String)
        case "WebFetch":
            guard let url = toolInput["url"] as? String else { return nil }
            self = .webFetch(url: url)
        case "WebSearch":
            guard let query = toolInput["query"] as? String else { return nil }
            self = .webSearch(query: query)
        default:
            self = .other(tool: toolName)
        }
    }
}

/// Where a call runs: Claude Code's working directory plus the two variables paths may use.
public struct ClassificationContext: Sendable, Equatable {
    public var cwd: String
    public var home: String
    public var temporaryDirectory: String?
    /// Detected from `cwd` when nil.
    public var projectRoot: String?

    public init(cwd: String, home: String, temporaryDirectory: String?, projectRoot: String? = nil) {
        self.cwd = cwd
        self.home = home
        self.temporaryDirectory = temporaryDirectory
        self.projectRoot = projectRoot
    }

    /// The current process's home and `$TMPDIR`, for the hook.
    public static func current(cwd: String) -> ClassificationContext {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        return ClassificationContext(cwd: cwd, home: environment["HOME"] ?? NSHomeDirectory(),
                                     temporaryDirectory: environment["TMPDIR"])
    }
}
