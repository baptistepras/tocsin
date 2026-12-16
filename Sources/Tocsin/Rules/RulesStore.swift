import Foundation
import Observation
import TocsinCore

/// `rules.json` as the rules editor changes it (SPEC 10.3). Changes stay in a draft until saved, so a command can be
/// tested with them first; the hook reads the file on its next call. A damaged file is never written over.
@MainActor
@Observable
final class RulesStore {
    /// What the hook uses now: the user's file, or the defaults when there is none or it is damaged.
    private(set) var saved: RuleDraft = RuleDraft.defaults
    var draft: RuleDraft = RuleDraft.defaults {
        didSet {
            if draft != oldValue { compile() }
        }
    }
    /// The draft compiled, for "Test a command"; nil when it has problems.
    private(set) var book: RuleBook?
    /// What keeps the draft from being saved.
    private(set) var issues: [RuleIssue] = []
    /// Whether `rules.json` exists, so Reset to defaults has something to remove.
    private(set) var hasFile: Bool = false
    /// Why `rules.json` could not be used (in English, from the core); saving is refused until it is fixed or reset.
    private(set) var fileIssue: String?
    /// Why the last save or reset failed.
    private(set) var problem: String?
    @ObservationIgnored private let files: TocsinFiles

    init(layout: StorageLayout) {
        files = TocsinFiles(layout: layout)
        compile()
    }

    /// The description of any rule the draft or Tocsin has, for test results.
    func description(of id: String) -> String? {
        let ruleSet: RuleSet = draft.ruleSet
        return ruleSet.simpleRules.first { $0.id == id }?.description ?? ruleSet.smartRules.first { $0.id == id }?.description
            ?? LockedRules.simpleRules.first { $0.id == id }?.description
    }

    private func compile() {
        do {
            book = try RuleBook(draft.ruleSet, check: .full)
            issues = []
        } catch {
            book = nil
            issues = error.issues
        }
    }

    var hasChanges: Bool { draft != saved }

    /// Reads the file again, keeping the draft when it has unsaved changes.
    func load() {
        let loaded: Loaded<RuleBook> = files.loadRules(check: .full)
        let keepDraft: Bool = hasChanges
        saved = RuleDraft(loaded.value.ruleSet)
        if !keepDraft { draft = saved }
        fileIssue = loaded.issue
        hasFile = FileManager.default.fileExists(atPath: files.layout.rulesFile)
    }

    func save() {
        guard fileIssue == nil, issues.isEmpty else { return }
        do {
            try files.save(draft.ruleSet)
            saved = draft
            hasFile = true
            problem = nil
        } catch {
            problem = "\(error)"
        }
    }

    func discard() {
        draft = saved
    }

    /// Removes `rules.json`, so the compiled-in rules apply again, and drops the draft.
    func resetToDefaults() {
        do {
            try files.resetRules()
            problem = nil
        } catch {
            problem = "\(error)"
        }
        draft = RuleDraft.defaults
        load()
    }
}
