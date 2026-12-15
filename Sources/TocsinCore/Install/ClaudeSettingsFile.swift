import Foundation

/// Claude Code's user settings file, changed the way the installer and the app's Repair button need: read whole,
/// changed as JSON, backed up, then replaced atomically. Nothing is written when the file cannot be read as JSON.
public struct ClaudeSettingsFile: Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }

    /// `$CLAUDE_CONFIG_DIR/settings.json` when that variable is set, as Claude Code does, else `~/.claude/settings.json`.
    public static func defaultPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let folder = environment["CLAUDE_CONFIG_DIR"], !folder.isEmpty {
            return PathTools.normalize(folder) + "/settings.json"
        }
        let home: String = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return PathTools.normalize(home) + "/.claude/settings.json"
    }

    /// What an update did.
    public struct Change: Sendable, Equatable {
        public var changed: Bool
        /// `-` and `+` lines, empty when nothing changed.
        public var diff: String
        /// The copy of the previous file, when there was one and it changed.
        public var backupPath: String?
        /// The file written: the path given, or the file its symlink points to.
        public var writtenPath: String
    }

    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        case unreadable(path: String, code: Int32)
        case tooLarge(path: String)
        case invalidJSON(path: String, JSONSyntaxError)
        case unexpectedShape(path: String, HookSettingsError)
        case writeFailed(path: String, String)

        public var description: String {
            switch self {
            case .unreadable(let path, let code): "cannot read \(path): \(String(cString: strerror(code)))"
            case .tooLarge(let path): "\(path) is larger than 8 MB"
            case .invalidJSON(let path, let error): "\(path) is not valid JSON (\(error)); nothing was changed"
            case .unexpectedShape(let path, let error): "\(path): \(error); nothing was changed"
            case .writeFailed(let path, let reason): "cannot write \(path): \(reason)"
            }
        }
    }

    /// The settings, `{}` when the file does not exist yet.
    public func read() throws(Failure) -> JSONValue {
        try load().value
    }

    /// Applies `transform` and writes the result when it differs, after copying the old file to
    /// `settings.json.tocsin-backup-<date>`. The file keeps its permissions, and a symlink is followed, so a settings
    /// file kept in a dotfiles repository stays there.
    public func update(now: Date = Date(),
                       _ transform: (JSONValue) throws(HookSettingsError) -> JSONValue) throws(Failure) -> Change {
        let (target, text, value, mode): (String, String?, JSONValue, mode_t) = try load()
        let updated: JSONValue
        do {
            updated = try transform(value)
        } catch {
            throw .unexpectedShape(path: target, error)
        }
        guard updated != value else { return Change(changed: false, diff: "", backupPath: nil, writtenPath: target) }
        let newText: String = updated.formatted() + "\n"
        var backup: String?
        do {
            try AtomicFile.createFolder(PathTools.parent(of: target))
            if let text {
                let copy: String = ClaudeSettingsFile.backupPath(for: target, at: now)
                try AtomicFile.write(Data(text.utf8), to: copy, permissions: 0o600)
                backup = copy
            }
            try AtomicFile.write(Data(newText.utf8), to: target, permissions: mode)
        } catch {
            throw .writeFailed(path: target, "\(error)")
        }
        return Change(changed: true, diff: LineDiff.unified(old: text ?? "", new: newText), backupPath: backup, writtenPath: target)
    }

    /// `settings.json.tocsin-backup-20261215-143012`, with `-2`, `-3`… when that name is taken.
    static func backupPath(for target: String, at date: Date) -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base: String = target + ".tocsin-backup-" + formatter.string(from: date)
        var candidate: String = base
        var counter: Int = 2
        while FileManager.default.fileExists(atPath: candidate) {
            candidate = base + "-\(counter)"
            counter += 1
        }
        return candidate
    }

    /// The file to read and write (a symlink's target), its text, its JSON and its permissions.
    private func load() throws(Failure) -> (target: String, text: String?, value: JSONValue, mode: mode_t) {
        var target: String = path
        if let resolved = realpath(path, nil) {
            target = String(cString: resolved)
            free(resolved)
        }
        var info: stat = stat()
        guard stat(target, &info) == 0 else {
            guard errno == ENOENT else { throw .unreadable(path: target, code: errno) }
            return (target, nil, .object([]), 0o600)
        }
        let data: Data
        switch AtomicFile.read(target, limit: TocsinFiles.maxFileBytes) {
        case .contents(let contents): data = contents
        case .tooLarge: throw .tooLarge(path: target)
        case .missing: throw .unreadable(path: target, code: info.st_mode & S_IFMT == S_IFDIR ? EISDIR : EACCES)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw .invalidJSON(path: target, JSONSyntaxError(message: "not UTF-8 text", line: 1, column: 1))
        }
        do {
            return (target, text, try JSONValue(parsing: data), info.st_mode & 0o777)
        } catch {
            throw .invalidJSON(path: target, error)
        }
    }
}
