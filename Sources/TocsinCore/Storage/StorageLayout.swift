import Foundation

/// Where Tocsin keeps its files (SPEC 11): everything under one folder, by default
/// `~/Library/Application Support/Tocsin/`.
public struct StorageLayout: Sendable, Equatable {
    public let root: String

    /// A layout rooted anywhere, for tests and tools.
    public init(root: String) {
        self.root = PathTools.normalize(root)
    }

    /// The standard folder in a home directory.
    public static func standard(home: String) -> StorageLayout {
        StorageLayout(root: PathTools.normalize(home) + "/Library/Application Support/Tocsin")
    }

    /// The standard folder for the current user, from `$HOME`, else the account's home directory.
    public static var current: StorageLayout {
        standard(home: ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory())
    }

    public var rulesFile: String { root + "/rules.json" }
    public var allowlistFile: String { root + "/allowlist.json" }
    public var settingsFile: String { root + "/settings.json" }
    public var logsFolder: String { root + "/logs" }
    public var socket: String { root + "/tocsin.sock" }
    public var binFolder: String { root + "/bin" }
    public var hookBinary: String { binFolder + "/tocsin-hook" }
    public var unhookScript: String { binFolder + "/tocsin-unhook" }
    /// Red calls handed back to Claude Code's prompt, waiting for what the user did in the terminal (SPEC 3.2.8).
    public var pendingFolder: String { root + "/pending" }

    /// The journal folder for the month of `date` in the time zone (`logs/2026-12`).
    public func monthlyLogFolder(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts: DateComponents = calendar.dateComponents([.year, .month], from: date)
        let month: String = String(format: "%04d-%02d", parts.year ?? 1970, parts.month ?? 1)
        return logsFolder + "/" + month
    }

    /// Creates the root, logs and bin folders, readable by the user only. Existing folders are kept as they are.
    public func createFolders() throws {
        for folder in [root, logsFolder, binFolder] {
            try AtomicFile.createFolder(folder)
        }
    }
}
