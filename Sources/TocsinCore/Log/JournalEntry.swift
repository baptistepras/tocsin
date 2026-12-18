import Foundation

/// One line of a journal (SPEC 11). Absent values are left out of the line.
public struct JournalEntry: Codable, Sendable, Equatable {
    public var id: String
    public var timestamp: Date
    public var event: Event
    /// For post and decision events: the `id` of the call's pre event.
    public var ref: String?

    public var sessionID: String?
    public var toolUseID: String?
    public var promptID: String?
    public var agentID: String?
    public var agentType: String?
    public var permissionMode: String?
    public var transcriptPath: String?
    public var cwd: String?
    public var projectName: String?
    public var projectRoot: String?

    public var toolName: String
    public var command: String?
    public var filePath: String?
    public var url: String?
    public var query: String?
    /// Claude's `description` of a Bash call.
    public var description: String?
    public var runInBackground: Bool?
    public var sudo: Bool?

    public var level: Level
    public var rules: [LoggedRule]?
    /// The "always allow" entries that made the call orange.
    public var allowedBy: [String]?

    public var decision: Decision?
    public var decisionSource: DecisionSource?
    /// How long the hook waited for the decision.
    public var waitMs: Int?

    public var exitCode: Int?
    public var durationMs: Int?
    public var interrupted: Bool?
    public var backgroundTaskID: String?
    public var backgroundOutputPath: String?

    /// Problems met while handling the event, such as a damaged settings file or an unreachable app.
    public var issues: [String]?

    public enum Event: String, Codable, Sendable {
        case pre, post, decision
    }

    /// What happened to a red call.
    public enum Decision: String, Codable, Sendable {
        case allow, deny
        /// The hook fell back to Claude Code's own prompt.
        case ask
        /// After a fallback: the call never ran (refused in the terminal, or the turn ended).
        case notExecuted = "not-executed"
    }

    public enum DecisionSource: String, Codable, Sendable {
        case user
        case alwaysAllow = "always-allow"
        case timeoutFallback = "timeout-fallback"
        case appUnreachable = "app-unreachable"
        case terminal
        /// The hook failed internally and answered `ask`.
        case hookError = "hook-error"
        /// Protections are off: the red call did not wait, and Claude Code's own permissions decided.
        case protectionsOff = "protections-off"
    }

    enum CodingKeys: String, CodingKey {
        case id, timestamp, event, ref, cwd, command, url, query, description, sudo, level, rules, decision, interrupted, issues
        case sessionID = "session_id"
        case toolUseID = "tool_use_id"
        case promptID = "prompt_id"
        case agentID = "agent_id"
        case agentType = "agent_type"
        case permissionMode = "permission_mode"
        case transcriptPath = "transcript_path"
        case projectName = "project_name"
        case projectRoot = "project_root"
        case toolName = "tool_name"
        case filePath = "file_path"
        case runInBackground = "run_in_background"
        case allowedBy = "allowed_by"
        case decisionSource = "decision_source"
        case waitMs = "wait_ms"
        case exitCode = "exit_code"
        case durationMs = "duration_ms"
        case backgroundTaskID = "background_task_id"
        case backgroundOutputPath = "background_output_path"
    }

    /// An event about a call, with the fields every event shares. A pre event's id is derived from the call
    /// (see `preID`), so the post and decision events written later by other hook processes can point at it.
    public init(event: Event, call: ToolCall, level: Level, project: Project?, context: EventContext, at date: Date = Date()) {
        let pre: String? = JournalEntry.preID(context)
        id = event == .pre ? pre ?? UUID().uuidString : UUID().uuidString
        timestamp = date
        self.event = event
        ref = event == .pre ? nil : pre
        sessionID = context.sessionID
        toolUseID = context.toolUseID
        promptID = context.promptID
        agentID = context.agentID
        agentType = context.agentType
        permissionMode = context.permissionMode
        transcriptPath = context.transcriptPath
        cwd = context.cwd
        projectName = project?.name
        projectRoot = project?.root
        toolName = call.toolName
        self.level = level
        switch call {
        case .bash(let text, _): command = text
        case .fileEdit(_, let path), .read(let path): filePath = path
        case .search(_, let path): filePath = path
        case .webFetch(let address): url = address
        case .webSearch(let text): query = text
        case .other: break
        }
    }

    /// The pre event of a classified call: its level, rules, project and flags.
    public static func pre(call: ToolCall, classification: Classification, context: EventContext,
                           description: String? = nil, at date: Date = Date()) -> JournalEntry {
        var entry: JournalEntry = JournalEntry(event: .pre, call: call, level: classification.level,
                                               project: classification.project, context: context, at: date)
        entry.description = description
        if case .bash(_, let background) = call {
            entry.runInBackground = background
            entry.sudo = classification.usesSudo
        }
        let rules: [LoggedRule] = classification.matches.map(LoggedRule.init)
        entry.rules = rules.isEmpty ? nil : rules
        entry.allowedBy = classification.allowedBy.isEmpty ? nil : classification.allowedBy
        return entry
    }

    /// A decision or post event about the same call as this pre event: the shared fields are copied, `ref` points
    /// here, and the fields only a pre event has are left out.
    public func followUp(_ event: Event, at date: Date = Date()) -> JournalEntry {
        var entry: JournalEntry = self
        entry.id = UUID().uuidString
        entry.timestamp = date
        entry.event = event
        entry.ref = id
        entry.description = nil
        entry.runInBackground = nil
        entry.sudo = nil
        entry.rules = nil
        entry.allowedBy = nil
        entry.issues = nil
        return entry
    }

    /// The follow-up as journaled: its own fields, `ref`, the tool and level that route it, and `tool_use_id` to
    /// find it by hand, without the pre event's copies (session, command, project…), which readers join back
    /// through `ref`. A long command was otherwise written up to six times.
    public func compacted() -> JournalEntry {
        guard event != .pre, ref != nil else { return self }
        var entry: JournalEntry = JournalEntry(id: id, timestamp: timestamp, event: event, ref: ref, toolName: toolName, level: level)
        entry.toolUseID = toolUseID
        entry.allowedBy = allowedBy
        entry.decision = decision
        entry.decisionSource = decisionSource
        entry.waitMs = waitMs
        entry.exitCode = exitCode
        entry.durationMs = durationMs
        entry.interrupted = interrupted
        entry.backgroundTaskID = backgroundTaskID
        entry.backgroundOutputPath = backgroundOutputPath
        entry.issues = issues
        return entry
    }

    private init(id: String, timestamp: Date, event: Event, ref: String?, toolName: String, level: Level) {
        self.id = id
        self.timestamp = timestamp
        self.event = event
        self.ref = ref
        self.toolName = toolName
        self.level = level
    }

    /// The pre event id of a call: a UUID derived from its session and `tool_use_id`, so every hook process finds
    /// the same one. Nil without a `tool_use_id`.
    public static func preID(_ context: EventContext) -> String? {
        guard let toolUseID = context.toolUseID, !toolUseID.isEmpty else { return nil }
        let key: [UInt8] = Array(((context.sessionID ?? "") + "\n" + toolUseID).utf8)
        var bytes: [UInt8] = fnv1a(key, seed: 0xcbf2_9ce4_8422_2325) + fnv1a(key, seed: 0x8422_2325_cbf2_9ce4)
        bytes[6] = bytes[6] & 0x0F | 0x80  // version 8: custom (RFC 9562)
        bytes[8] = bytes[8] & 0x3F | 0x80  // RFC variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }

    private static func fnv1a(_ bytes: [UInt8], seed: UInt64) -> [UInt8] {
        var hash: UInt64 = seed
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return (0..<8).map { UInt8(truncatingIfNeeded: hash >> (56 - 8 * $0)) }
    }
}

/// The hook payload fields that say where an event comes from.
public struct EventContext: Sendable, Equatable {
    public var sessionID: String?
    public var toolUseID: String?
    public var promptID: String?
    public var agentID: String?
    public var agentType: String?
    public var permissionMode: String?
    public var transcriptPath: String?
    public var cwd: String?

    public init(sessionID: String? = nil, toolUseID: String? = nil, promptID: String? = nil, agentID: String? = nil,
                agentType: String? = nil, permissionMode: String? = nil, transcriptPath: String? = nil, cwd: String? = nil) {
        self.sessionID = sessionID
        self.toolUseID = toolUseID
        self.promptID = promptID
        self.agentID = agentID
        self.agentType = agentType
        self.permissionMode = permissionMode
        self.transcriptPath = transcriptPath
        self.cwd = cwd
    }
}

/// A rule that matched, as journaled: script findings keep their file and line in `culprit`.
public struct LoggedRule: Codable, Sendable, Equatable {
    public var ruleID: String
    public var level: Level
    public var culprit: String
    public var note: String?
    public var locked: Bool?

    enum CodingKeys: String, CodingKey {
        case level, culprit, note, locked
        case ruleID = "rule_id"
    }

    public init(_ match: RuleMatch) {
        ruleID = match.ruleID
        level = match.level
        culprit = match.culprit
        note = match.note
        locked = match.isLocked ? true : nil
    }
}

extension ToolCall {
    /// The tool's name as Claude Code sends it.
    public var toolName: String {
        switch self {
        case .bash: "Bash"
        case .fileEdit(let tool, _), .search(let tool, _), .other(let tool): tool
        case .read: "Read"
        case .webFetch: "WebFetch"
        case .webSearch: "WebSearch"
        }
    }
}
