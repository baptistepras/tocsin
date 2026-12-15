import Foundation
import TocsinCore

/// Red calls handed back to Claude Code's own prompt (`ask`), until the hook learns what the user did in the
/// terminal (SPEC 3.2.8). Each is one file in `pending/`, named after its session and pre event, holding the pre event.
struct PendingFallbacks {
    let folder: String
    let timeZone: TimeZone

    /// Files older than this are resolved as not executed by any session's resolution pass.
    static let staleAfter: TimeInterval = 7 * 24 * 3600

    /// A pending call read back.
    struct Item {
        let path: String
        let entry: JournalEntry
        let modified: Date
    }

    /// Session ids are UUIDs; anything else is reduced to safe file name characters.
    static func sessionKey(_ sessionID: String?) -> String {
        let allowed: Set<Character> = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let key: String = String((sessionID ?? "").filter { allowed.contains($0) }.prefix(100))
        return key.isEmpty ? "none" : key
    }

    func path(sessionID: String?, preID: String) -> String {
        folder + "/" + PendingFallbacks.sessionKey(sessionID) + "." + preID + ".json"
    }

    /// Records a call answered with `ask`. Needs the pre event's derived id, so calls without `tool_use_id` are not kept.
    func add(_ pre: JournalEntry) throws {
        guard pre.toolUseID != nil, JournalEntry.preID(context(of: pre)) == pre.id else { return }
        let line: Data = try JSONLines.encoder(timeZone: timeZone).encode(pre)
        try AtomicFile.createFolder(folder)
        try AtomicFile.write(line, to: path(sessionID: pre.sessionID, preID: pre.id))
    }

    /// The pending call for this pre event, if there is one.
    func item(sessionID: String?, preID: String) -> Item? {
        read(path(sessionID: sessionID, preID: preID))
    }

    /// The calls of a session, then those of any session left pending for longer than `staleAfter`.
    func items(sessionID: String?, now: Date) -> (session: [Item], stale: [Item]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return ([], []) }
        let prefix: String = PendingFallbacks.sessionKey(sessionID) + "."
        var session: [Item] = []
        var stale: [Item] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            guard let item = read(folder + "/" + name) else { continue }
            if name.hasPrefix(prefix) {
                session.append(item)
            } else if now.timeIntervalSince(item.modified) > PendingFallbacks.staleAfter {
                stale.append(item)
            }
        }
        return (session, stale)
    }

    /// Removes a resolved call. False when another hook process removed it first, so only one of them logs it.
    func remove(_ item: Item) -> Bool {
        unlink(item.path) == 0
    }

    private func read(_ path: String) -> Item? {
        var info: stat = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              case .contents(let data) = AtomicFile.read(path, limit: 16 << 20),
              let entry = try? JSONLines.decoder(timeZone: timeZone).decode(JournalEntry.self, from: data) else { return nil }
        let modified: Date = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        return Item(path: path, entry: entry, modified: modified)
    }

    private func context(of entry: JournalEntry) -> EventContext {
        EventContext(sessionID: entry.sessionID, toolUseID: entry.toolUseID)
    }
}
