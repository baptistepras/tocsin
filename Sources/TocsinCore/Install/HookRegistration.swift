import Foundation

/// Tocsin's hook entries in Claude Code's settings (SPEC 3.1), and how to add them to a settings file or take them
/// out without touching anything else. A handler is Tocsin's when its `command` contains `tocsin-hook`, the test
/// `tocsin-unhook` uses too.
public struct HookRegistration: Sendable, Equatable {
    /// The hook binary registered.
    public var hookPath: String
    /// Its arguments: `hook`, preceded by `--root <folder>` for a folder other than the standard one.
    public var arguments: [String]

    /// The tools PreToolUse watches. `MultiEdit`, `Grep` and `Glob` no longer exist in Claude Code 2.1.337, but
    /// keeping them costs nothing and covers other versions.
    public static let preToolUseMatcher: String = "Bash|Write|Edit|MultiEdit|NotebookEdit|Read|Grep|Glob|WebFetch|WebSearch"
    /// Claude Code waits this long for PreToolUse; the blocking timeout itself is enforced inside the hook.
    public static let blockingTimeout: Int = 86_400
    /// The other events only log, so a short timeout is enough.
    public static let eventTimeout: Int = 30

    public init(hookPath: String, arguments: [String] = ["hook"]) {
        self.hookPath = hookPath
        self.arguments = arguments
    }

    /// The registration for a Tocsin folder: its `bin/tocsin-hook`, with `--root` unless it is the standard folder.
    public static func forLayout(_ layout: StorageLayout, standard: StorageLayout = .current) -> HookRegistration {
        HookRegistration(hookPath: layout.hookBinary, arguments: layout == standard ? ["hook"] : ["--root", layout.root, "hook"])
    }

    /// Each event with the group Tocsin adds to it, in the order they are added.
    public var groups: [(event: String, group: JSONValue)] {
        let blocking: JSONValue = handler(timeout: HookRegistration.blockingTimeout, blockOnFailure: true)
        let logging: JSONValue = handler(timeout: HookRegistration.eventTimeout, blockOnFailure: false)
        return [
            ("PreToolUse", .object([("matcher", .string(HookRegistration.preToolUseMatcher)), ("hooks", .array([blocking]))])),
            ("PostToolUse", .object([("matcher", .string("Bash")), ("hooks", .array([logging]))])),
            ("PostToolUseFailure", .object([("matcher", .string("Bash")), ("hooks", .array([logging]))])),
            ("UserPromptSubmit", .object([("hooks", .array([logging]))])),
            ("Stop", .object([("hooks", .array([logging]))])),
            ("SessionEnd", .object([("hooks", .array([logging]))])),
        ]
    }

    /// One handler. `args` makes Claude Code start the binary directly, without a shell, so the space in
    /// "Application Support" needs no quoting. `onFailure: "block"` blocks a call when the hook crashes.
    private func handler(timeout: Int, blockOnFailure: Bool) -> JSONValue {
        var members: [(key: String, value: JSONValue)] = [
            ("type", .string("command")),
            ("command", .string(hookPath)),
            ("args", .array(arguments.map(JSONValue.string))),
            ("timeout", .number(String(timeout))),
        ]
        if blockOnFailure { members.append(("onFailure", .string("block"))) }
        return .object(members)
    }

    public static func isTocsinHandler(_ handler: JSONValue) -> Bool {
        guard case .string(let command)? = handler["command"] else { return false }
        return command.contains("tocsin-hook")
    }

    /// The settings with Tocsin's entries, current ones replacing any older ones. Settings that already hold
    /// exactly the current entries come back unchanged, wherever they sit.
    public func merged(into settings: JSONValue) throws(HookSettingsError) -> JSONValue {
        if try status(of: settings) == .installed { return settings }
        guard case .object = settings else { throw .notAnObject }
        let hooks: JSONValue = settings["hooks"] ?? .object([])
        guard case .object(let events) = hooks else { throw .hooksNotAnObject }
        let ours: [String: JSONValue] = Dictionary(groups.map { ($0.event, $0.group) }, uniquingKeysWith: { first, _ in first })
        var newEvents: [(key: String, value: JSONValue)] = []
        for (event, value) in events {
            guard case .array(let list) = value else {
                if ours[event] != nil { throw .eventNotAnArray(event) }
                newEvents.append((event, value))
                continue
            }
            let (kept, removed): ([JSONValue], Int) = HookRegistration.strip(list)
            if let group = ours[event] {
                newEvents.append((event, .array(kept + [group])))
            } else if !kept.isEmpty || removed == 0 {
                newEvents.append((event, .array(kept)))
            }
        }
        for (event, group) in groups where !events.contains(where: { $0.key == event }) {
            newEvents.append((event, .array([group])))
        }
        var result: JSONValue = settings
        result.set("hooks", .object(newEvents))
        return result
    }

    /// The settings without Tocsin's handlers, and how many were removed. A group, event list or `hooks` object
    /// that only held Tocsin's handlers goes too; anything that was already empty stays.
    public static func removing(from settings: JSONValue) throws(HookSettingsError) -> (settings: JSONValue, removed: Int) {
        guard case .object = settings else { throw .notAnObject }
        guard let hooks = settings["hooks"] else { return (settings, 0) }
        guard case .object(let events) = hooks else { throw .hooksNotAnObject }
        var removed: Int = 0
        var keptEvents: [(key: String, value: JSONValue)] = []
        for (event, value) in events {
            // A shape Claude Code would not accept either is left as it is
            guard case .array(let list) = value else {
                keptEvents.append((event, value))
                continue
            }
            let (kept, removedHere): ([JSONValue], Int) = strip(list)
            removed += removedHere
            if !kept.isEmpty || removedHere == 0 { keptEvents.append((event, .array(kept))) }
        }
        var result: JSONValue = settings
        if keptEvents.isEmpty && removed > 0 {
            result.remove("hooks")
        } else {
            result.set("hooks", .object(keptEvents))
        }
        return (result, removed)
    }

    /// An event's groups without Tocsin's handlers: a group left empty by that goes, others are kept as they are.
    private static func strip(_ groups: [JSONValue]) -> (kept: [JSONValue], removed: Int) {
        var kept: [JSONValue] = []
        var removed: Int = 0
        for group in groups {
            guard case .array(let handlers)? = group["hooks"] else {
                kept.append(group)
                continue
            }
            let rest: [JSONValue] = handlers.filter { !isTocsinHandler($0) }
            removed += handlers.count - rest.count
            if rest.count == handlers.count {
                kept.append(group)
            } else if !rest.isEmpty {
                var trimmed: JSONValue = group
                trimmed.set("hooks", .array(rest))
                kept.append(trimmed)
            }
        }
        return (kept, removed)
    }

    /// Installed when each event holds Tocsin's group exactly as it would be added, and no other Tocsin handler
    /// exists; outdated when some Tocsin handlers exist otherwise; missing when there are none.
    public func status(of settings: JSONValue) throws(HookSettingsError) -> HookStatus {
        let removed: Int = try HookRegistration.removing(from: settings).removed
        guard removed > 0 else { return .missing }
        guard removed == groups.count else { return .outdated }
        for (event, group) in groups {
            guard case .array(let list)? = settings["hooks"]?[event], list.contains(group) else { return .outdated }
        }
        return .installed
    }
}

public enum HookStatus: String, Sendable, Equatable {
    case installed
    /// Some of Tocsin's handlers are there, but not exactly the current ones (an older version, a hand edit, an
    /// entry removed): installing again repairs them.
    case outdated
    case missing
}

/// A settings file whose shape Tocsin cannot safely change.
public enum HookSettingsError: Error, Sendable, Equatable, CustomStringConvertible {
    case notAnObject
    case hooksNotAnObject
    case eventNotAnArray(String)

    public var description: String {
        switch self {
        case .notAnObject: "the settings are not a JSON object"
        case .hooksNotAnObject: "\"hooks\" is not a JSON object"
        case .eventNotAnArray(let event): "\"hooks\".\"\(event)\" is not a list"
        }
    }
}
