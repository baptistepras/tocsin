import Foundation

/// Path arithmetic on absolute POSIX paths, shared by the real and the virtual file systems.
public enum PathTools {
    /// Splits an absolute path into components, dropping empty ones.
    public static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// Joins components into an absolute path.
    public static func join(_ components: [String]) -> String {
        "/" + components.joined(separator: "/")
    }

    /// The parent folder (`/` for top-level paths and for `/` itself).
    public static func parent(of path: String) -> String {
        join(Array(components(path).dropLast()))
    }

    /// The last component, or `/` for the root.
    public static func lastComponent(_ path: String) -> String {
        components(path).last ?? "/"
    }

    /// Makes a path absolute against a folder, without touching `.` or `..`.
    public static func absolute(_ path: String, from directory: String) -> String {
        path.hasPrefix("/") ? path : (directory.hasSuffix("/") ? directory + path : directory + "/" + path)
    }

    /// Removes `.` and `..` textually, the way the path reads.
    public static func normalize(_ path: String) -> String {
        var result: [String] = []
        for component in components(path) {
            switch component {
            case ".": continue
            case "..": if !result.isEmpty { result.removeLast() }
            default: result.append(component)
            }
        }
        return join(result)
    }

    /// Resolves symlinks component by component, like `realpath`, but also for paths that do not
    /// exist yet: missing components are kept as written below the deepest existing parent.
    public static func resolve(_ path: String, in fileSystem: some FileSystemProbe) -> String {
        var pending: [String] = components(path)
        var resolved: [String] = []
        var hops: Int = 0
        while !pending.isEmpty {
            let component: String = pending.removeFirst()
            switch component {
            case ".":
                continue
            case "..":
                if !resolved.isEmpty { resolved.removeLast() }
                continue
            default:
                break
            }
            let candidate: String = join(resolved + [component])
            if hops < 40, let target = fileSystem.symlinkTarget(of: candidate) {
                hops += 1
                if target.hasPrefix("/") { resolved = [] }
                pending = components(target) + pending
            } else {
                resolved.append(component)
            }
        }
        return join(resolved)
    }

    /// Whether `path` is `ancestor` or lies below it (both absolute and normalized).
    public static func isInside(_ path: String, _ ancestor: String) -> Bool {
        if ancestor == "/" { return true }
        return path == ancestor || path.hasPrefix(ancestor + "/")
    }
}
