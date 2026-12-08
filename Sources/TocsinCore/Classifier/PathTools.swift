import Foundation

/// Path arithmetic on absolute POSIX paths, shared by the real and the virtual file systems.
public enum PathTools {
    /// Splits an absolute path into components, dropping empty ones.
    public static func components(_ path: String) -> [String] {
        path.utf8.split(separator: slash).map { String(Substring($0)) }
    }

    /// The last `count` components (fewer when the path is shorter), in order.
    static func lastComponents(_ path: String, count: Int) -> [String] {
        var result: [String] = []
        var end: String.Index = path.endIndex
        var index: String.Index = path.endIndex
        let bytes: String.UTF8View = path.utf8
        while result.count < count, index > bytes.startIndex {
            let previous: String.Index = bytes.index(before: index)
            if bytes[previous] == slash {
                if previous < end, bytes.index(after: previous) < end { result.append(String(path[bytes.index(after: previous)..<end])) }
                end = previous
            }
            index = previous
        }
        if result.count < count, bytes.startIndex < end { result.append(String(path[bytes.startIndex..<end])) }
        return result.reversed()
    }

    private static let slash: UInt8 = UInt8(ascii: "/")
    private static let dot: UInt8 = UInt8(ascii: ".")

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
        if isNormalized(path) { return path }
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

    /// Whether `normalize` would return the path unchanged: absolute, with no empty, `.` or `..` component.
    private static func isNormalized(_ path: String) -> Bool {
        let bytes: String.UTF8View = path.utf8
        guard bytes.first == slash else { return false }
        if bytes.count == 1 { return true }
        // Length of the current component, and whether it is made of dots only.
        var length: Int = -1
        var dots: Bool = true
        for byte in bytes {
            if byte == slash {
                if length == 0 || (length >= 0 && dots && length <= 2) { return false }
                length = 0
                dots = true
            } else {
                length += 1
                if byte != dot { dots = false }
            }
        }
        return !(length == 0 || (dots && length <= 2))
    }

    /// Resolves symlinks component by component, like `realpath`, but also for paths that do not
    /// exist yet: missing components are kept as written below the deepest existing parent.
    public static func resolve(_ path: String, in fileSystem: some FileSystemProbe) -> String {
        // Components still to visit, last one first; `current` is the resolved part, "" for the root.
        var pending: [String] = components(path).reversed()
        var resolved: [String] = []
        var current: String = ""
        var hops: Int = 0
        while let component = pending.popLast() {
            switch component {
            case ".":
                continue
            case "..":
                if !resolved.isEmpty {
                    resolved.removeLast()
                    current = resolved.isEmpty ? "" : join(resolved)
                }
                continue
            default:
                break
            }
            let candidate: String = current + "/" + component
            if hops < 40, let target = fileSystem.symlinkTarget(of: candidate) {
                hops += 1
                if target.hasPrefix("/") {
                    resolved = []
                    current = ""
                }
                pending.append(contentsOf: components(target).reversed())
            } else {
                resolved.append(component)
                current = candidate
            }
        }
        return current.isEmpty ? "/" : current
    }

    /// Whether `path` is `ancestor` or lies below it (both absolute and normalized).
    public static func isInside(_ path: String, _ ancestor: String) -> Bool {
        if ancestor == "/" { return true }
        return path == ancestor || path.hasPrefix(ancestor + "/")
    }
}
