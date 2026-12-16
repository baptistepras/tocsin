import Foundation

/// How far an "always allow" entry reaches (SPEC 6).
public enum AllowScope: String, Codable, Sendable, CaseIterable {
    /// This exact command, in this project: the default and the most prudent.
    case exactCommand = "exact-command"
    /// Every match of this rule, in this project.
    case ruleInProject = "rule-in-project"
    /// Every match of this rule, in every project.
    case ruleEverywhere = "rule-everywhere"

    /// Narrower scopes come first, so uses are credited to the most specific entry.
    var specificity: Int {
        switch self {
        case .exactCommand: 0
        case .ruleInProject: 1
        case .ruleEverywhere: 2
        }
    }
}

/// A red reason an exact-command entry was granted for: the rule and the words it matched.
public struct AllowedReason: Codable, Sendable, Hashable {
    public var ruleID: String
    public var culprit: String

    enum CodingKeys: String, CodingKey {
        case culprit
        case ruleID = "rule_id"
    }
}

/// One "always allow" entry.
public struct AllowEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var scope: AllowScope
    /// The rule, for the two rule scopes.
    public var ruleID: String?
    /// The exact command (see `ToolCall.subject`), for the exact scope.
    public var command: String?
    /// For the exact scope: the red reasons it covers. A reason that appears later (a script that
    /// gained an `rm -rf`) is not covered, so the command turns red again.
    public var reasons: [AllowedReason]?
    /// Nil for the "everywhere" scope.
    public var projectRoot: String?
    public var createdAt: Date
    public var useCount: Int
    public var lastUsedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, scope, command, reasons
        case ruleID = "rule_id"
        case projectRoot = "project_root"
        case createdAt = "created_at"
        case useCount = "use_count"
        case lastUsedAt = "last_used_at"
    }

    /// Whether this entry covers one red match of a call.
    func covers(_ match: RuleMatch, subject: String, projectRoot root: String) -> Bool {
        guard !match.isLocked else { return false }
        switch scope {
        case .exactCommand:
            return projectRoot == root && command == subject
                && (reasons ?? []).contains(AllowedReason(ruleID: match.ruleID, culprit: match.culprit))
        case .ruleInProject:
            return projectRoot == root && ruleID == match.ruleID
        case .ruleEverywhere:
            return ruleID == match.ruleID
        }
    }
}

/// Why an entry cannot be created.
public enum AllowlistError: Error, Sendable, Equatable {
    /// The call has red matches from locked rules (tool protection): the button is hidden for them.
    case locked(ruleIDs: [String])
    /// The call has no red match to allow.
    case nothingToAllow
}

/// The "always allow" entries, and how they turn red calls orange.
public struct Allowlist: Codable, Sendable, Equatable {
    public static let currentVersion: Int = 1

    public var version: Int
    public var entries: [AllowEntry]

    public init(entries: [AllowEntry] = []) {
        self.version = Allowlist.currentVersion
        self.entries = entries
    }

    /// The call with its level set to orange when every red reason is covered by an entry; otherwise unchanged.
    /// Locked matches are never covered, so tool protection always stays red.
    public func apply(to classification: Classification, subject: String) -> Classification {
        guard classification.level == .red else { return classification }
        let root: String = classification.project.root
        var used: [String] = []
        for match in classification.matches(at: .red) {
            guard let entry = coveringEntry(for: match, subject: subject, projectRoot: root) else { return classification }
            if !used.contains(entry.id) { used.append(entry.id) }
        }
        var result: Classification = classification
        result.level = .orange
        result.allowedBy = used
        return result
    }

    /// The most specific entry covering a match, if any.
    func coveringEntry(for match: RuleMatch, subject: String, projectRoot: String) -> AllowEntry? {
        entries.filter { $0.covers(match, subject: subject, projectRoot: projectRoot) }
            .min { $0.scope.specificity < $1.scope.specificity }
    }

    /// Adds what it takes for this call to be orange from now on, in the chosen scope, and returns the
    /// entries created or extended. The rule scopes add one entry per red rule not yet covered.
    @discardableResult
    public mutating func allow(_ classification: Classification, subject: String, scope: AllowScope,
                               now: Date = Date(), makeID: () -> String = { UUID().uuidString }) throws(AllowlistError) -> [AllowEntry] {
        try allow(red: classification.matches(at: .red), subject: subject, projectRoot: classification.project.root,
                  scope: scope, now: now, makeID: makeID)
    }

    /// The same, from a journaled pre event, as the app has it when the user clicks "Always allow…".
    @discardableResult
    public mutating func allow(_ entry: JournalEntry, scope: AllowScope, now: Date = Date(),
                               makeID: () -> String = { UUID().uuidString }) throws(AllowlistError) -> [AllowEntry] {
        guard let call = entry.call, let root = entry.projectRoot else { throw .nothingToAllow }
        return try allow(red: entry.redMatches, subject: call.subject, projectRoot: root, scope: scope, now: now, makeID: makeID)
    }

    private mutating func allow(red: [RuleMatch], subject: String, projectRoot root: String, scope: AllowScope,
                                now: Date, makeID: () -> String) throws(AllowlistError) -> [AllowEntry] {
        let locked: [String] = red.filter(\.isLocked).map(\.ruleID)
        guard locked.isEmpty else { throw .locked(ruleIDs: Array(Set(locked)).sorted()) }
        let uncovered: [RuleMatch] = red.filter { coveringEntry(for: $0, subject: subject, projectRoot: root) == nil }
        guard !uncovered.isEmpty else {
            if red.isEmpty { throw .nothingToAllow }
            return []
        }
        switch scope {
        case .exactCommand:
            let reasons: [AllowedReason] = uncovered.map { AllowedReason(ruleID: $0.ruleID, culprit: $0.culprit) }
            if let index = entries.firstIndex(where: { $0.scope == .exactCommand && $0.command == subject && $0.projectRoot == root }) {
                let merged: [AllowedReason] = (entries[index].reasons ?? []) + reasons.filter { !(entries[index].reasons ?? []).contains($0) }
                entries[index].reasons = merged
                return [entries[index]]
            }
            let entry: AllowEntry = AllowEntry(id: makeID(), scope: scope, ruleID: nil, command: subject, reasons: reasons,
                                               projectRoot: root, createdAt: now, useCount: 0, lastUsedAt: nil)
            entries.append(entry)
            return [entry]
        case .ruleInProject, .ruleEverywhere:
            var created: [AllowEntry] = []
            var seen: Set<String> = []
            for match in uncovered where seen.insert(match.ruleID).inserted {
                let entry: AllowEntry = AllowEntry(id: makeID(), scope: scope, ruleID: match.ruleID, command: nil, reasons: nil,
                                                   projectRoot: scope == .ruleInProject ? root : nil, createdAt: now,
                                                   useCount: 0, lastUsedAt: nil)
                entries.append(entry)
                created.append(entry)
            }
            return created
        }
    }

    /// Removes an entry; true when it existed. It applies from now on and cannot undo what already ran.
    @discardableResult
    public mutating func revoke(_ id: String) -> Bool {
        let before: Int = entries.count
        entries.removeAll { $0.id == id }
        return entries.count != before
    }

    /// Counts one use of each entry that made a call orange.
    public mutating func recordUse(of ids: [String], at date: Date = Date()) {
        for index in entries.indices where ids.contains(entries[index].id) {
            entries[index].useCount += 1
            entries[index].lastUsedAt = date
        }
    }

    /// Reads an allowlist file.
    public init(json: Data) throws {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self = try decoder.decode(Allowlist.self, from: json)
    }

    /// Writes the allowlist as pretty, stable JSON.
    public func jsonData() throws -> Data {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

extension JournalEntry {
    /// The call this entry is about, rebuilt from its fields; nil when a field it needs is missing.
    public var call: ToolCall? {
        switch toolName {
        case "Bash": command.map { .bash(command: $0, runInBackground: runInBackground ?? false) }
        case "Write", "Edit", "MultiEdit", "NotebookEdit": filePath.map { .fileEdit(tool: toolName, path: $0) }
        case "Read": filePath.map { .read(path: $0) }
        case "Grep", "Glob": .search(tool: toolName, path: filePath)
        case "WebFetch": url.map { .webFetch(url: $0) }
        case "WebSearch": query.map { .webSearch(query: $0) }
        default: .other(tool: toolName)
        }
    }

    /// The red rules matched, as the classifier gave them. An orange call keeps the red rules "always allow" covered.
    public var redMatches: [RuleMatch] {
        (rules ?? []).filter { $0.level == .red }.map {
            RuleMatch(ruleID: $0.ruleID, level: $0.level, culprit: $0.culprit, note: $0.note, isLocked: $0.locked ?? false)
        }
    }

    /// The warnings of the call's locked rules, most serious first: when there is one, the banner asks for a
    /// confirmation before allowing.
    public var protectionWarnings: [ProtectionWarning] {
        Set(redMatches.filter(\.isLocked).map { LockedRules.warning(for: $0.ruleID) ?? .toolProtection }).sorted()
    }

    /// Whether "Always allow…" applies: a red call with no tool protection rule (SPEC 6), whose command and project
    /// are known.
    public var canAlwaysAllow: Bool {
        let red: [RuleMatch] = redMatches
        return level == .red && !red.isEmpty && !red.contains(where: \.isLocked) && call != nil && projectRoot != nil
    }
}
