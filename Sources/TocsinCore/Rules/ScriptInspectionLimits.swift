import Foundation

/// How much script inspection reads for one command (SPEC 5.9, plan 7.4): `script_inspection` in `rules.json`.
/// Each budget is per command and 0 means unlimited; reading stops at the first budget reached.
public struct ScriptInspectionLimits: Codable, Sendable, Equatable {
    /// Levels of imports, sourced files and scripts run by scripts followed past the first script; nil for unlimited.
    public var importDepth: Int?
    public var timeBudgetMilliseconds: Int
    /// Bytes read across all files.
    public var totalBytes: Int
    public var maxFiles: Int
    /// A larger file is not read ("too large, not analyzed").
    public var maxFileBytes: Int

    public static let defaults: ScriptInspectionLimits = ScriptInspectionLimits(
        importDepth: 2, timeBudgetMilliseconds: 200, totalBytes: 16 << 20, maxFiles: 200, maxFileBytes: 1 << 20)

    /// The word `import_depth` takes for no limit.
    public static let unlimited: String = "unlimited"

    public init(importDepth: Int?, timeBudgetMilliseconds: Int, totalBytes: Int, maxFiles: Int, maxFileBytes: Int) {
        self.importDepth = importDepth
        self.timeBudgetMilliseconds = timeBudgetMilliseconds
        self.totalBytes = totalBytes
        self.maxFiles = maxFiles
        self.maxFileBytes = maxFileBytes
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case importDepth = "import_depth"
        case timeBudgetMilliseconds = "time_budget_ms"
        case totalBytes = "total_bytes"
        case maxFiles = "max_files"
        case maxFileBytes = "max_file_bytes"
    }

    /// A missing key keeps its default; `import_depth` is a number or "unlimited".
    public init(from decoder: any Decoder) throws {
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
        let base: ScriptInspectionLimits = .defaults
        if !container.contains(.importDepth) {
            importDepth = base.importDepth
        } else if let depth = try? container.decode(Int.self, forKey: .importDepth) {
            importDepth = depth
        } else if try container.decode(String.self, forKey: .importDepth) == ScriptInspectionLimits.unlimited {
            importDepth = nil
        } else {
            throw DecodingError.dataCorruptedError(forKey: .importDepth, in: container,
                                                   debugDescription: "expected a number or \"unlimited\"")
        }
        timeBudgetMilliseconds = try container.decodeIfPresent(Int.self, forKey: .timeBudgetMilliseconds) ?? base.timeBudgetMilliseconds
        totalBytes = try container.decodeIfPresent(Int.self, forKey: .totalBytes) ?? base.totalBytes
        maxFiles = try container.decodeIfPresent(Int.self, forKey: .maxFiles) ?? base.maxFiles
        maxFileBytes = try container.decodeIfPresent(Int.self, forKey: .maxFileBytes) ?? base.maxFileBytes
    }

    public func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys> = encoder.container(keyedBy: CodingKeys.self)
        if let importDepth {
            try container.encode(importDepth, forKey: .importDepth)
        } else {
            try container.encode(ScriptInspectionLimits.unlimited, forKey: .importDepth)
        }
        try container.encode(timeBudgetMilliseconds, forKey: .timeBudgetMilliseconds)
        try container.encode(totalBytes, forKey: .totalBytes)
        try container.encode(maxFiles, forKey: .maxFiles)
        try container.encode(maxFileBytes, forKey: .maxFileBytes)
    }

    /// Problems with the values, by key.
    func issues() -> [(key: String, message: String)] {
        var issues: [(key: String, message: String)] = []
        if let importDepth, importDepth < 0 { issues.append((CodingKeys.importDepth.rawValue, "must be 0 or more, or \"unlimited\"")) }
        let budgets: [(CodingKeys, Int)] = [(.timeBudgetMilliseconds, timeBudgetMilliseconds), (.totalBytes, totalBytes),
                                            (.maxFiles, maxFiles), (.maxFileBytes, maxFileBytes)]
        for (key, value) in budgets where value < 0 {
            issues.append((key.rawValue, "must be 0 (unlimited) or more"))
        }
        return issues
    }
}

/// Monotonic time in nanoseconds, for the time budget of script inspection. Tests pass a fake one.
public protocol InspectionClock: Sendable {
    func nanoseconds() -> UInt64
}

/// The Mac's uptime clock, which does not jump when the date is set.
public struct UptimeClock: InspectionClock {
    public init() {}

    public func nanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }
}

/// What script inspection has read for one command: every file read at most once, and the budgets used.
/// Shared by every copy of the analyzer, so imports, sourced files and scripts run by scripts count together.
final class InspectionBudget {
    let limits: ScriptInspectionLimits
    private let clock: any InspectionClock
    private let start: UInt64
    private var inspected: Set<String> = []
    private(set) var files: Int = 0
    private(set) var bytes: Int = 0
    /// Set when a budget is reached: nothing more is read for this command.
    private(set) var isExhausted: Bool = false
    /// Whether "not fully analyzed" was already reported.
    var isReported: Bool = false

    /// The clock is read every this many tokens inside a file.
    static let tokensBetweenClockChecks: Int = 4096

    init(limits: ScriptInspectionLimits, clock: any InspectionClock) {
        self.limits = limits
        self.clock = clock
        start = clock.nanoseconds()
    }

    /// The deepest script level read: 1 is the script the command runs.
    var maxScriptLevel: Int {
        guard let depth = limits.importDepth else { return Int.max }
        return min(depth, 1 << 20) + 1
    }

    /// What reading a file gave.
    enum Read {
        case text(String)
        case missing
        case tooLarge
        case binary
        /// Read before for this command (only asked with `once`).
        case alreadyRead
        /// A budget is reached.
        case stopped
    }

    /// Reads a file within the budgets. With `once`, a file already read for this command gives `alreadyRead`,
    /// so an import loop ends at once.
    func read(_ path: String, in fileSystem: any FileSystemProbe, once: Bool) -> Read {
        if once, inspected.contains(path) { return .alreadyRead }
        guard !shouldStop(), limits.maxFiles == 0 || files < limits.maxFiles else {
            isExhausted = true
            return .stopped
        }
        switch fileSystem.read(path, limit: limits.maxFileBytes == 0 ? Int.max : limits.maxFileBytes) {
        case .missing:
            return .missing
        case .tooLarge:
            return .tooLarge
        case .contents(let data):
            files += 1
            bytes += data.count
            if once { inspected.insert(path) }
            if limits.totalBytes > 0, bytes > limits.totalBytes {
                isExhausted = true
                return .stopped
            }
            guard let text = ShellAnalyzer.text(of: data) else { return .binary }
            return .text(text)
        }
    }

    /// Whether reading must stop: a budget was reached, or the time budget is spent now.
    func shouldStop() -> Bool {
        if isExhausted { return true }
        guard limits.timeBudgetMilliseconds > 0 else { return false }
        let elapsed: UInt64 = clock.nanoseconds() &- start
        if elapsed >= UInt64(limits.timeBudgetMilliseconds) * 1_000_000 { isExhausted = true }
        return isExhausted
    }
}
