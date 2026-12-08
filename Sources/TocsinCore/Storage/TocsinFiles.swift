import Foundation

/// A value read from disk, with what went wrong if the file could not be used as it is.
public struct Loaded<Value: Sendable>: Sendable {
    public let value: Value
    /// Nil when the file was read fine or was simply missing.
    public let issue: String?
}

/// Reads and writes `settings.json`, `allowlist.json` and `rules.json`. The hook reads all three on every call;
/// only the app writes them, atomically. Reading never fails: a missing file gives the defaults, and a damaged one
/// gives the defaults with an issue to report. A damaged file is left on disk untouched, so nothing is lost.
public struct TocsinFiles: Sendable {
    public let layout: StorageLayout
    /// Files larger than this are not read.
    public static let maxFileBytes: Int = 8 << 20

    public init(layout: StorageLayout = .current) {
        self.layout = layout
    }

    /// The settings, over the defaults for anything missing or invalid.
    public func loadSettings() -> Loaded<Settings> {
        load(layout.settingsFile, defaults: { Settings.defaults }, decode: Settings.init(json:))
    }

    /// The always-allow entries. When the file is damaged, none apply, so covered commands turn red again.
    public func loadAllowlist() -> Loaded<Allowlist> {
        load(layout.allowlistFile, defaults: { Allowlist() }, decode: Allowlist.init(json:))
    }

    /// The rules: the user's file when there is one and it is valid, else the compiled-in defaults.
    /// The hook uses the fast check; the app checks files in full before writing them.
    public func loadRules(check: RuleCheck = .fast) -> Loaded<RuleBook> {
        load(layout.rulesFile, defaults: {
            do {
                return try RuleBook.loadDefaults(check: check)
            } catch {
                preconditionFailure("Data/rules.json does not load: \(error)")
            }
        }, decode: { data throws -> RuleBook in try RuleBook(json: data, check: check) })
    }

    public func save(_ settings: Settings) throws {
        try AtomicFile.write(try settings.jsonData(), to: layout.settingsFile)
    }

    public func save(_ allowlist: Allowlist) throws {
        try AtomicFile.write(try allowlist.jsonData(), to: layout.allowlistFile)
    }

    /// Writes a rule set after a full check, so a file the hook would refuse is never written.
    public func save(_ rules: RuleSet) throws {
        _ = try RuleBook(rules, check: .full)
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicFile.write(try encoder.encode(rules), to: layout.rulesFile)
    }

    /// Removes the user's rules file, so the compiled-in defaults apply again ("Reset to defaults").
    public func resetRules() throws {
        guard unlink(layout.rulesFile) == 0 || errno == ENOENT else {
            throw StorageError(operation: "remove", path: layout.rulesFile, code: errno)
        }
    }

    /// Reads a file, building the defaults only when the file is missing or unusable.
    private func load<Value: Sendable>(_ path: String, defaults: () -> Value, decode: (Data) throws -> Value) -> Loaded<Value> {
        let name: String = PathTools.lastComponent(path)
        switch AtomicFile.read(path, limit: TocsinFiles.maxFileBytes) {
        case .missing:
            return Loaded(value: defaults(), issue: nil)
        case .tooLarge(let size):
            return Loaded(value: defaults(), issue: "\(name) is too large (\(size) bytes), defaults used")
        case .contents(let data):
            do {
                return Loaded(value: try decode(data), issue: nil)
            } catch {
                return Loaded(value: defaults(), issue: "\(name) could not be read, defaults used: \(error)")
            }
        }
    }
}
