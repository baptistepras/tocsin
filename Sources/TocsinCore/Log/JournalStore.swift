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

/// Appends entries to the daily JSONL journals and reads them back (SPEC 11): one folder per day inside its month,
/// `logs/2026-12/2026-12-18/all.jsonl`. Several hooks write at once: each line is written whole under an exclusive
/// `flock`, so lines never interleave. A past day's journals may be compressed (`all.jsonl.gz`); reading takes both.
public struct JournalStore: Sendable {
    public let layout: StorageLayout
    /// The time zone of timestamps and of the day and month folders.
    public let timeZone: TimeZone
    /// How long an append waits for another writer's lock before giving up.
    public let lockTimeout: TimeInterval

    public init(layout: StorageLayout = .current, timeZone: TimeZone = .current, lockTimeout: TimeInterval = 2) {
        self.layout = layout
        self.timeZone = timeZone
        self.lockTimeout = lockTimeout
    }

    var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// The month folder name of a date, such as `2026-12`.
    public func month(of date: Date) -> String {
        PathTools.lastComponent(layout.monthlyLogFolder(for: date, timeZone: timeZone))
    }

    /// The day folder name of a date, such as `2026-12-18`.
    public func day(of date: Date) -> String {
        let parts: DateComponents = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    public func path(of journal: JournalName, day: String) -> String {
        dayFolder(day) + "/" + journal.fileName
    }

    func dayFolder(_ day: String) -> String {
        layout.logsFolder + "/" + day.prefix(7) + "/" + day
    }

    /// A month-long journal, as written before the daily ones; the maintenance splits it into days.
    func legacyPath(of journal: JournalName, month: String) -> String {
        layout.logsFolder + "/" + month + "/" + journal.fileName
    }

    /// Appends the entry to each journal it belongs to, in its day's folder. Follow-ups are written compacted,
    /// unless `compact` is false (a post event whose pre event was not found). Every journal is tried; the first
    /// failure is thrown afterwards.
    public func append(_ entry: JournalEntry, compact: Bool = true) throws {
        let line: Data = try encodedLine(compact ? entry.compacted() : entry)
        let day: String = day(of: entry.timestamp)
        var failure: (any Error)?
        for journal in JournalName.routes(for: entry) {
            do {
                try JournalFile.append(line, to: path(of: journal, day: day), lockTimeout: lockTimeout)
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

    /// Reads a day's journal, compressed and plain; a missing file is empty, and lines that do not decode (or a
    /// damaged compressed file) are counted, not returned.
    public func read(_ journal: JournalName, day: String) -> JournalContents {
        readFile(path(of: journal, day: day))
    }

    /// The lines of a journal file and of its compressed copy, oldest first.
    func readFile(_ path: String) -> JournalContents {
        var contents: JournalContents = JournalContents(entries: [], invalidLines: 0)
        let decoder: JSONDecoder = JSONLines.decoder(timeZone: timeZone)
        for data in fileData(path) {
            guard let data else {
                contents.invalidLines += 1
                continue
            }
            for line in data.split(separator: UInt8(ascii: "\n")) where !line.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") }) {
                if let entry = try? decoder.decode(JournalEntry.self, from: line) {
                    contents.entries.append(entry)
                } else {
                    contents.invalidLines += 1
                }
            }
        }
        return contents
    }

    /// The bytes of `path.gz` then `path`, those that exist; nil for a compressed file that does not decompress.
    func fileData(_ path: String) -> [Data?] {
        var parts: [Data?] = []
        if let packed = FileManager.default.contents(atPath: path + ".gz") { parts.append(try? Gzip.decompress(packed)) }
        if let plain = FileManager.default.contents(atPath: path) { parts.append(plain) }
        return parts
    }

    /// The entry with this `id`, searched backwards from the end of a journal of `date`'s day, then of the day before
    /// (and in month-long journals not split yet). Only the last `maxBytes` of each file are read, so this is for
    /// recent entries, such as the pre event of a call that just finished.
    public func findEntry(id: String, in journal: JournalName, near date: Date = Date(), maxBytes: Int = 4 << 20) -> JournalEntry? {
        let needle: Data = Data(("\"id\":\"" + id + "\"").utf8)
        let decoder: JSONDecoder = JSONLines.decoder(timeZone: timeZone)
        let yesterday: Date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        var paths: [String] = [path(of: journal, day: day(of: date)), path(of: journal, day: day(of: yesterday))]
        paths += Set([month(of: date), month(of: yesterday)]).sorted(by: >).map { legacyPath(of: journal, month: $0) }
        func match(_ line: Data) -> JournalEntry? {
            guard line.range(of: needle) != nil, let entry = try? decoder.decode(JournalEntry.self, from: line), entry.id == id else { return nil }
            return entry
        }
        for path in paths {
            if var lines = BackwardLines(path: path, maxBytes: maxBytes, maxLineBytes: IPCMessage.maxLineBytes, chunkBytes: 64 << 10) {
                while let line = lines.next() {
                    if let entry = match(line) { return entry }
                }
            }
            // A day compressed early: read whole, newest line first
            if let packed = FileManager.default.contents(atPath: path + ".gz"), let data = try? Gzip.decompress(packed, limit: 256 << 20) {
                for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
                    if let entry = match(Data(line)) { return entry }
                }
            }
        }
        return nil
    }

    /// The month folders that hold journals, oldest first.
    public func months() -> [String] {
        let names: [String] = (try? FileManager.default.contentsOfDirectory(atPath: layout.logsFolder)) ?? []
        return names.filter { JournalStore.monthIndex($0) != nil && (!days(in: $0).isEmpty || hasLegacyJournals(month: $0)) }.sorted()
    }

    /// The day folders of a month, oldest first.
    public func days(in month: String) -> [String] {
        let names: [String] = (try? FileManager.default.contentsOfDirectory(atPath: layout.logsFolder + "/" + month)) ?? []
        return names.filter { $0.hasPrefix(month + "-") && dayStart($0) != nil }.sorted()
    }

    /// Every day folder, oldest first.
    public func days() -> [String] {
        let names: [String] = (try? FileManager.default.contentsOfDirectory(atPath: layout.logsFolder)) ?? []
        return names.filter { JournalStore.monthIndex($0) != nil }.sorted().flatMap { days(in: $0) }
    }

    func hasLegacyJournals(month: String) -> Bool {
        JournalName.allCases.contains { FileManager.default.fileExists(atPath: legacyPath(of: $0, month: month)) }
    }

    /// The first instant of a day folder's day, or nil for any other name.
    func dayStart(_ name: String) -> Date? {
        let bytes: [UInt8] = Array(name.utf8)
        guard bytes.count == 10, bytes[7] == UInt8(ascii: "-"), JournalStore.monthIndex(String(name.prefix(7))) != nil,
              let day = Int(name.suffix(2)), (1...31).contains(day), bytes[8...9].allSatisfy({ (48...57).contains($0) }),
              let year = Int(name.prefix(4)), let month = Int(name.dropFirst(5).prefix(2)) else { return nil }
        let parts: DateComponents = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: parts), self.day(of: date) == name else { return nil }
        return date
    }

    /// The first instant after a day folder's day.
    func dayEnd(_ name: String) -> Date? {
        dayStart(name).flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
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
