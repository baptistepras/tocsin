import Foundation
import Observation
import TocsinCore

/// `allowlist.json` as the banners change it (SPEC 6): "Always allow…", Revoke, and the use count of each entry
/// that turns a call orange. The file is read again before each change, and a damaged file is never written over,
/// so entries that could not be read are not lost.
@MainActor
@Observable
final class AllowlistStore {
    /// Changes after each save, so the Always allowed page reads the file again.
    private(set) var revision: Int = 0
    @ObservationIgnored private let files: TocsinFiles

    enum Failure: Error {
        /// The file could not be read; the reason is in English, from the core.
        case damaged(String)
        case refused(AllowlistError)
        case notSaved(String)
    }

    init(layout: StorageLayout) {
        files = TocsinFiles(layout: layout)
    }

    /// Adds the entries that make this call orange from now on, and returns their ids for the hook's journal.
    func allow(_ entry: JournalEntry, scope: AllowScope) -> Result<[String], Failure> {
        update { (allowlist: inout Allowlist) throws(Failure) -> [String] in
            do throws(AllowlistError) {
                return try allowlist.allow(entry, scope: scope).map(\.id)
            } catch {
                throw .refused(error)
            }
        }
    }

    /// Removes entries. It applies from now on and cannot undo what already ran.
    func revoke(_ ids: [String]) -> Result<Void, Failure> {
        update { (allowlist: inout Allowlist) throws(Failure) in
            for id in ids { allowlist.revoke(id) }
        }
    }

    /// The entries as the file holds them now.
    func load() -> Loaded<Allowlist> {
        files.loadAllowlist()
    }

    /// Counts a use of the entries that turned a call orange. Failures are ignored: it is only a statistic.
    func recordUse(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        _ = update { (allowlist: inout Allowlist) throws(Failure) in allowlist.recordUse(of: ids) }
    }

    private func update<Value>(_ change: (inout Allowlist) throws(Failure) -> Value) -> Result<Value, Failure> {
        let loaded: Loaded<Allowlist> = files.loadAllowlist()
        if let issue = loaded.issue { return .failure(.damaged(issue)) }
        var allowlist: Allowlist = loaded.value
        do {
            let value: Value = try change(&allowlist)
            if allowlist != loaded.value {
                try files.save(allowlist)
                revision += 1
            }
            return .success(value)
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.notSaved("\(error)"))
        }
    }
}
