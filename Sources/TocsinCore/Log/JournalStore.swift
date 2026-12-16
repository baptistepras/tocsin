import Foundation

/// The journal files of a month (SPEC 11).
public enum JournalName: String, Sendable, CaseIterable {
    /// Every Bash event.
    case all
    case red, orange, yellow
    /// File edits, web access and secret reads.
    case filesWeb = "files-web"

    public var fileName: String { rawValue + ".jsonl" }

    /// Where an entry goes: Bash events to `all`, other tools to `files-web`, and every red, orange or yellow
    /// event also to its color's journal.
    public static func routes(for entry: JournalEntry) -> [JournalName] {
        var names: [JournalName] = [entry.toolName == "Bash" ? .all : .filesWeb]
        switch entry.level {
        case .red: names.append(.red)
        case .orange: names.append(.orange)
        case .yellow: names.append(.yellow)
        case .normal: break
        }
        return names
    }
}

/// A journal read back: the entries in order, and how many lines could not be read.
public struct JournalContents: Sendable {
    public var entries: [JournalEntry]
    public var invalidLines: Int
}

/// Appends entries to the monthly JSONL journals and reads them back. Several hooks write at once: each line is
/// written whole under an exclusive `flock`, so lines never interleave.
public struct JournalStore: Sendable {
    public let layout: StorageLayout
    /// The time zone of timestamps and of the monthly folders.
    public let timeZone: TimeZone
    /// How long an append waits for another writer's lock before giving up.
    public let lockTimeout: TimeInterval

    public init(layout: StorageLayout = .current, timeZone: TimeZone = .current, lockTimeout: TimeInterval = 2) {
        self.layout = layout
        self.timeZone = timeZone
        self.lockTimeout = lockTimeout
    }

    /// The month folder name of a date, such as `2026-12`.
    public func month(of date: Date) -> String {
        PathTools.lastComponent(layout.monthlyLogFolder(for: date, timeZone: timeZone))
    }

    public func path(of journal: JournalName, month: String) -> String {
        layout.logsFolder + "/" + month + "/" + journal.fileName
    }

    /// Appends the entry to each journal it belongs to, in its month's folder. Every journal is tried; the first
    /// failure is thrown afterwards.
    public func append(_ entry: JournalEntry) throws {
        let line: Data = try encodedLine(entry)
        let month: String = month(of: entry.timestamp)
        var failure: (any Error)?
        for journal in JournalName.routes(for: entry) {
            do {
                try JournalFile.append(line, to: path(of: journal, month: month), lockTimeout: lockTimeout)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    /// The entry as one JSON line, newline included.
    public func encodedLine(_ entry: JournalEntry) throws -> Data {
        let encoder: JSONEncoder = JSONLines.encoder(timeZone: timeZone)
        var line: Data = try encoder.encode(entry)
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// Reads a journal; a missing file is empty, and lines that do not decode are counted, not returned.
    public func read(_ journal: JournalName, month: String) -> JournalContents {
        guard let data = FileManager.default.contents(atPath: path(of: journal, month: month)) else {
            return JournalContents(entries: [], invalidLines: 0)
        }
        let decoder: JSONDecoder = JSONLines.decoder(timeZone: timeZone)
        var contents: JournalContents = JournalContents(entries: [], invalidLines: 0)
        for line in data.split(separator: UInt8(ascii: "\n")) where !line.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") }) {
            if let entry = try? decoder.decode(JournalEntry.self, from: line) {
                contents.entries.append(entry)
            } else {
                contents.invalidLines += 1
            }
        }
        return contents
    }

    /// The entry with this `id`, searched backwards from the end of a journal in `date`'s month, then in the month
    /// before. Only the last `maxBytes` of each file are read, so this is for recent entries, such as the pre event
    /// of a call that just finished.
    public func findEntry(id: String, in journal: JournalName, near date: Date = Date(), maxBytes: Int = 4 << 20) -> JournalEntry? {
        let needle: Data = Data(("\"id\":\"" + id + "\"").utf8)
        let decoder: JSONDecoder = JSONLines.decoder(timeZone: timeZone)
        var months: [String] = [month(of: date)]
        if let index = JournalStore.monthIndex(months[0]) {
            months.append(String(format: "%04d-%02d", (index - 1) / 12, (index - 1) % 12 + 1))
        }
        for month in months {
            guard var lines = BackwardLines(path: path(of: journal, month: month), maxBytes: maxBytes,
                                            maxLineBytes: IPCMessage.maxLineBytes, chunkBytes: 64 << 10) else { continue }
            while let line = lines.next() {
                guard line.range(of: needle) != nil, let entry = try? decoder.decode(JournalEntry.self, from: line),
                      entry.id == id else { continue }
                return entry
            }
        }
        return nil
    }

    /// The month folders present, oldest first.
    public func months() -> [String] {
        let names: [String] = (try? FileManager.default.contentsOfDirectory(atPath: layout.logsFolder)) ?? []
        return names.filter { JournalStore.monthIndex($0) != nil }.sorted()
    }

    /// The month folders that ended more than `retentionMonths` months before `now`'s month, oldest first.
    public func expiredMonths(retentionMonths: Int, now: Date = Date()) -> [String] {
        guard let current = JournalStore.monthIndex(month(of: now)) else { return [] }
        let oldest: Int = current - max(retentionMonths, 0)
        return months().filter { (JournalStore.monthIndex($0) ?? oldest) < oldest }
    }

    /// Removes the expired month folders, so at least `retentionMonths` full months stay. Returns the removed folder
    /// names; other files in `logs/` are left alone.
    @discardableResult
    public func prune(retentionMonths: Int, now: Date = Date()) throws -> [String] {
        var removed: [String] = []
        for name in expiredMonths(retentionMonths: retentionMonths, now: now) {
            try FileManager.default.removeItem(atPath: layout.logsFolder + "/" + name)
            removed.append(name)
        }
        return removed
    }

    /// `2026-12` as a count of months, or nil for any other name.
    static func monthIndex(_ name: String) -> Int? {
        let bytes: [UInt8] = Array(name.utf8)
        let digits: ClosedRange<UInt8> = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard bytes.count == 7, bytes[4] == UInt8(ascii: "-"),
              bytes[0..<4].allSatisfy(digits.contains), bytes[5..<7].allSatisfy(digits.contains),
              let year = Int(name.prefix(4)), let month = Int(name.suffix(2)), (1...12).contains(month) else { return nil }
        return year * 12 + month - 1
    }
}

/// Locked appends to one file.
enum JournalFile {
    /// Appends `line` under an exclusive lock, creating the file (`0600`) and its folders (`0700`) when missing.
    /// If the file does not end with a newline (a writer died mid-line), one is added first, so the damage stays
    /// on that one line.
    static func append(_ line: Data, to path: String, lockTimeout: TimeInterval) throws {
        let flags: Int32 = O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW
        var descriptor: Int32 = open(path, flags, 0o600)
        if descriptor < 0, errno == ENOENT {
            try AtomicFile.createFolder(PathTools.parent(of: path))
            descriptor = open(path, flags, 0o600)
        }
        guard descriptor >= 0 else { throw StorageError(operation: "open", path: path, code: errno) }
        defer { close(descriptor) }
        try lock(descriptor, path: path, timeout: lockTimeout)
        defer { flock(descriptor, LOCK_UN) }

        var info: stat = stat()
        guard fstat(descriptor, &info) == 0 else { throw StorageError(operation: "stat", path: path, code: errno) }
        var data: Data = line
        if info.st_size > 0 && !endsWithNewline(path: path, size: info.st_size) {
            data.insert(UInt8(ascii: "\n"), at: 0)
        }
        try AtomicFile.writeAll(data, to: descriptor, path: path)
    }

    private static func lock(_ descriptor: Int32, path: String, timeout: TimeInterval) throws {
        let deadline: UInt64 = DispatchTime.now().uptimeNanoseconds + UInt64(max(timeout, 0) * 1_000_000_000)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let failure: Int32 = errno
            guard failure == EWOULDBLOCK || failure == EINTR else {
                throw StorageError(operation: "lock", path: path, code: failure)
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else {
                throw StorageError(operation: "lock", path: path, code: ETIMEDOUT)
            }
            usleep(200)
        }
    }

    /// Reads the last byte through a separate read-only descriptor (the append one cannot read).
    private static func endsWithNewline(path: String, size: off_t) -> Bool {
        let reader: Int32 = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard reader >= 0 else { return true }
        defer { close(reader) }
        var last: UInt8 = 0
        return pread(reader, &last, 1, size - 1) != 1 || last == UInt8(ascii: "\n")
    }
}
