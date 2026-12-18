import Foundation
import TocsinCore

/// One run of the hook: reads the event Claude Code sends, logs it, tells the app, and for a red PreToolUse waits
/// for the decision (SPEC 3.1 and 3.2). It never fails loudly: whatever goes wrong is logged, and a PreToolUse that
/// cannot be checked is answered with `ask`, so Claude Code's own prompt decides.
struct Hook {
    let layout: StorageLayout
    let files: TocsinFiles
    let journal: JournalStore
    let client: IPCClient
    let pending: PendingFallbacks

    init(layout: StorageLayout) {
        self.layout = layout
        files = TocsinFiles(layout: layout)
        journal = JournalStore(layout: layout)
        client = IPCClient(socketPath: layout.socket)
        pending = PendingFallbacks(folder: layout.pendingFolder, timeZone: .current)
    }

    /// Handles one payload and returns what to print, if anything.
    func handle(_ data: Result<Data, HookInput.Failure>) -> HookAnswer? {
        let input: HookInput
        do {
            input = try HookInput(data: data.get())
        } catch {
            return unreadable(error)
        }
        switch input.event {
        case "PreToolUse":
            return preToolUse(input)
        case "PostToolUse", "PostToolUseFailure":
            postToolUse(input)
        case "UserPromptSubmit", "Stop", "SessionEnd":
            resolveFallbacks(input)
        default:
            break
        }
        return nil
    }

    private func preToolUse(_ input: HookInput) -> HookAnswer? {
        let start: Date = Date()
        guard let call = input.call else {
            return hookError(input, reason: "\(input.toolName ?? "the tool") input lacks a required field")
        }
        let rules: Loaded<RuleBook> = files.loadRules()
        var issues: [String] = rules.issue.map { ["rules.json: " + $0] } ?? []
        let cwd: String = input.context.cwd.flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath
        var classification: Classification = Classifier(rules: rules.value).classify(call, context: .current(cwd: cwd))
        if classification.level == .red {
            let allowlist: Loaded<Allowlist> = files.loadAllowlist()
            if let issue = allowlist.issue { issues.append("allowlist.json: " + issue) }
            classification = allowlist.value.apply(to: classification, subject: call.subject)
        }
        // Ordinary reads and other tools are not journaled
        guard classification.journal != .none else { return nil }
        var pre: JournalEntry = JournalEntry.pre(call: call, classification: classification, context: input.context,
                                                 description: input.description, at: start)
        pre.issues = issues.isEmpty ? nil : issues
        guard classification.level == .red else {
            record(pre)
            return nil
        }
        let settings: Loaded<Settings> = files.loadSettings()
        if let issue = settings.issue { pre.issues = (pre.issues ?? []) + ["settings.json: " + issue] }
        // Protections off: a banner like a yellow one, no waiting. Tool protection still blocks.
        if settings.value.protectionsOff, !classification.matches(at: .red).contains(where: \.isLocked) {
            record(pre)
            var decision: JournalEntry = pre.followUp(.decision)
            decision.decision = .allow
            decision.decisionSource = .protectionsOff
            decision.waitMs = 0
            record(decision)
            return nil
        }
        return decide(pre, settings: settings.value, start: start)
    }

    /// A red call not covered by "always allow": the app shows a banner, and the hook waits for the answer.
    private func decide(_ pre: JournalEntry, settings: Settings, start: Date) -> HookAnswer {
        var pre: JournalEntry = pre
        let seconds: Int = settings.redBlockingSeconds
        append(&pre)
        let request: DecisionRequest = DecisionRequest(entry: pre, timeoutMs: seconds * 1000)
        let reply: IPCClient.Reply = client.request(.decisionRequest(request), timeout: TimeInterval(seconds))
        var decision: JournalEntry = pre.followUp(.decision)
        decision.waitMs = Int(Date().timeIntervalSince(start) * 1000)
        switch reply {
        case .message(.decision(let answer)) where answer.id == pre.id:
            decision.decision = answer.verdict == .allow ? .allow : .deny
            decision.decisionSource = .user
            decision.allowedBy = answer.allowedBy.flatMap { $0.isEmpty ? nil : $0 }
            record(decision)
            return answer.verdict == .allow
                ? .allow(reason: "Allowed by the user in Tocsin")
                : .deny(reason: "Denied by the user in Tocsin")
        case .message(.error(_, let reason)):
            return fallBack(pre, decision: decision, source: .appUnreachable,
                            reason: "Tocsin flagged this call as red (\(culprits(pre))), and the Tocsin app could not ask for a decision: \(reason).")
        case .timedOut:
            return fallBack(pre, decision: decision, source: .timeoutFallback,
                            reason: "Tocsin flagged this call as red (\(culprits(pre))) and got no answer in the app in time.")
        default:
            return fallBack(pre, decision: decision, source: .appUnreachable,
                            reason: "Tocsin flagged this call as red (\(culprits(pre))), and the Tocsin app is not running.")
        }
    }

    /// Hands the call back to Claude Code's own prompt, and remembers it until the terminal's answer is known.
    private func fallBack(_ pre: JournalEntry, decision: JournalEntry, source: JournalEntry.DecisionSource,
                          reason: String) -> HookAnswer {
        var decision: JournalEntry = decision
        decision.decision = .ask
        decision.decisionSource = source
        do {
            try pending.add(pre)
        } catch {
            decision.issues = ["pending: \(error)"]
        }
        record(decision)
        return .ask(reason: reason)
    }

    /// The call could not be checked: logged with the reason, and answered with `ask`.
    private func hookError(_ input: HookInput, reason: String) -> HookAnswer {
        let call: ToolCall = input.call ?? .other(tool: input.toolName ?? "unknown")
        var pre: JournalEntry = JournalEntry(event: .pre, call: call, level: .normal, project: nil, context: input.context)
        pre.issues = [reason]
        append(&pre)
        var decision: JournalEntry = pre.followUp(.decision)
        decision.waitMs = 0
        return fallBack(pre, decision: decision, source: .hookError, reason: "Tocsin could not check this call: \(reason).")
    }

    /// A payload that cannot be read at all. Claude Code always sends JSON, so this is most likely a PreToolUse
    /// gone wrong; `ask` is the safe answer.
    private func unreadable(_ failure: HookInput.Failure) -> HookAnswer {
        var entry: JournalEntry = JournalEntry(event: .pre, call: .other(tool: "unknown"), level: .normal, project: nil,
                                               context: EventContext())
        entry.issues = [failure.description]
        record(entry)
        return .ask(reason: "Tocsin could not check this call: \(failure.description).")
    }

    private func culprits(_ entry: JournalEntry) -> String {
        let red: [String] = (entry.rules ?? []).filter { $0.level == .red }.map(\.culprit)
        var seen: Set<String> = []
        let unique: [String] = red.filter { seen.insert($0).inserted }
        return unique.isEmpty ? "red" : unique.prefix(3).joined(separator: ", ")
    }

    private func postToolUse(_ input: HookInput) {
        let call: ToolCall = input.call ?? .other(tool: input.toolName ?? "unknown")
        var pre: JournalEntry?
        if let preID = JournalEntry.preID(input.context) {
            // A call handed back to the terminal ran: the user allowed it there
            if let item = pending.item(sessionID: input.context.sessionID, preID: preID) {
                pre = item.entry
                if pending.remove(item) {
                    var decision: JournalEntry = item.entry.followUp(.decision)
                    decision.decision = .allow
                    decision.decisionSource = .terminal
                    record(decision)
                }
            }
            pre = pre ?? journal.findEntry(id: preID, in: call.toolName == "Bash" ? .all : .filesWeb)
        }
        var post: JournalEntry
        if let pre {
            post = pre.followUp(.post)
        } else {
            // No pre event to point at (an old journal, or a call made before Tocsin was installed): classify again
            let cwd: String = input.context.cwd ?? FileManager.default.currentDirectoryPath
            let classification: Classification = Classifier(rules: files.loadRules().value).classify(call, context: .current(cwd: cwd))
            guard classification.journal != .none else { return }
            post = JournalEntry(event: .post, call: call, level: classification.level, project: classification.project,
                                context: input.context)
            post.issues = ["pre event not found; level computed again"]
        }
        // Without a pre event to join, the post keeps the command and the rest
        let compact: Bool = pre != nil
        post.exitCode = input.exitCode
        post.durationMs = input.durationMs
        post.interrupted = input.interrupted
        post.backgroundTaskID = input.toolResponse["backgroundTaskId"] as? String
        post.backgroundOutputPath = input.toolResponse["backgroundOutputPath"] as? String
        record(post, compact: compact)
    }

    /// Settles the session's calls handed back to the terminal whose PostToolUse never came: the transcript says
    /// whether the user refused them there. A refusal fires no hook, so this is the only way to know.
    private func resolveFallbacks(_ input: HookInput) {
        let now: Date = Date()
        let (session, stale): ([PendingFallbacks.Item], [PendingFallbacks.Item]) = pending.items(sessionID: input.context.sessionID, now: now)
        let turnEnded: Bool = input.event != "UserPromptSubmit"
        for item in session {
            guard let toolUseID = item.entry.toolUseID,
                  let transcript = (item.entry.transcriptPath ?? input.context.transcriptPath) else { continue }
            let path: String = TranscriptReader.path(transcriptPath: transcript, agentID: item.entry.agentID)
            let outcome: TranscriptReader.Outcome = TranscriptReader(path: path).outcome(of: toolUseID).value
            var issue: String?
            let decision: JournalEntry.Decision
            switch outcome {
            case .succeeded, .failed:
                decision = .allow
            case .rejected:
                decision = .deny
            case .blockedByHook:
                decision = .notExecuted
                issue = "blocked by another hook"
            case .noResult where turnEnded:
                decision = .notExecuted
            case .notFound where input.event == "SessionEnd":
                decision = .notExecuted
                issue = "call not found in the transcript"
            case .noResult, .notFound:
                continue
            }
            settle(item, decision: decision, issue: issue, at: now)
        }
        for item in stale {
            settle(item, decision: .notExecuted, issue: "outcome unknown after 7 days", at: now)
        }
    }

    private func settle(_ item: PendingFallbacks.Item, decision: JournalEntry.Decision, issue: String?, at date: Date) {
        guard pending.remove(item) else { return }
        var entry: JournalEntry = item.entry.followUp(.decision, at: date)
        entry.decision = decision
        entry.decisionSource = .terminal
        entry.issues = issue.map { [$0] }
        record(entry)
    }

    /// Appends to the journals, follow-ups compacted; a failure is noted in the entry's issues, for the app.
    private func append(_ entry: inout JournalEntry, compact: Bool = true) {
        do {
            try journal.append(entry, compact: compact)
        } catch {
            entry.issues = (entry.issues ?? []) + ["journal: \(error)"]
        }
    }

    /// Logs the entry and sends it to the app, whole, without waiting.
    private func record(_ entry: JournalEntry, compact: Bool = true) {
        var entry: JournalEntry = entry
        append(&entry, compact: compact)
        client.send(.event(entry))
    }
}
