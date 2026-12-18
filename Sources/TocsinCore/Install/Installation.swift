import Foundation

/// The file side of installing and uninstalling Tocsin from the app (plan step 8.1), as `scripts/install.sh` and
/// `scripts/uninstall.sh` do it from a terminal.
public enum Installation {
    /// Copies the hook binary, and `tocsin-unhook` when given, into the bin folder. Each file is copied under a
    /// temporary name and then renamed, so a hook starting meanwhile runs the old file or the whole new one.
    public static func placeHelpers(hook: String, unhook: String?, layout: StorageLayout) throws(Failure) {
        do {
            try layout.createFolders()
        } catch {
            throw .files("\(error)")
        }
        try place(hook, at: layout.hookBinary)
        if let unhook { try place(unhook, at: layout.unhookScript) }
    }

    /// Removes Tocsin's hook entries, the first step of an uninstall. Fails without writing when the file cannot
    /// be read as JSON, and fails when it still names `tocsin-hook` afterwards (a hand-made entry of another
    /// shape): removing the binary then would block every Bash call.
    @discardableResult
    public static func removeHooks(_ file: ClaudeSettingsFile) throws(Failure) -> ClaudeSettingsFile.Change {
        let change: ClaudeSettingsFile.Change
        do {
            change = try file.update { settings throws(HookSettingsError) in try HookRegistration.removing(from: settings).settings }
            if try file.read().formatted().contains("tocsin-hook") { throw Failure.hooksStillThere(path: change.writtenPath) }
        } catch let failure as ClaudeSettingsFile.Failure {
            throw .settings(failure)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .files("\(error)")
        }
        return change
    }

    /// Removes Tocsin's folder (settings, rules, always allowed list, hook binary, journals), or everything in it
    /// but `logs/`.
    public static func removeFiles(_ layout: StorageLayout, keepLogs: Bool) throws(Failure) {
        let manager: FileManager = FileManager.default
        guard manager.fileExists(atPath: layout.root) else { return }
        do {
            guard keepLogs else { return try manager.removeItem(atPath: layout.root) }
            for name in try manager.contentsOfDirectory(atPath: layout.root) where layout.root + "/" + name != layout.logsFolder {
                try manager.removeItem(atPath: layout.root + "/" + name)
            }
        } catch {
            throw .files("\(error)")
        }
    }

    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        case settings(ClaudeSettingsFile.Failure)
        case hooksStillThere(path: String)
        case files(String)

        public var description: String {
            switch self {
            case .settings(let failure): failure.description
            case .hooksStillThere(let path): "\(path) still mentions tocsin-hook; remove those entries by hand"
            case .files(let reason): reason
            }
        }
    }

    private static func place(_ source: String, at target: String) throws(Failure) {
        let temporary: String = target + ".tmp.\(getpid())"
        let manager: FileManager = FileManager.default
        try? manager.removeItem(atPath: temporary)
        do {
            try manager.copyItem(atPath: source, toPath: temporary)
        } catch {
            throw .files("cannot copy \(source): \(error)")
        }
        guard chmod(temporary, 0o755) == 0, rename(temporary, target) == 0 else {
            let reason: String = String(cString: strerror(errno))
            try? manager.removeItem(atPath: temporary)
            throw .files("cannot install \(target): \(reason)")
        }
    }
}
