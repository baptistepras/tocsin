import Foundation

/// A path list (safe, secret, protected, …) prepared for one context: `~` and `$TMPDIR` expanded, and
/// every location kept both as written and with symlinks resolved, so either spelling matches.
struct PathSet {
    /// A location: a literal folder, then glob components below it (`~/.claude/projects` + `*/memory`).
    struct Location {
        let prefix: String
        let globs: [Glob]
        /// `prefix` with a trailing slash, and its number of components.
        private let boundary: String
        private let depth: Int

        init(prefix: String, globs: [Glob]) {
            self.prefix = prefix
            self.globs = globs
            boundary = prefix == "/" ? "/" : prefix + "/"
            depth = PathTools.components(prefix).count
        }

        /// Whether the path is the prefix or lies below it, comparing bytes (both are normalized).
        func isAbove(_ path: String) -> Bool {
            path.utf8.starts(with: boundary.utf8) || path == prefix
        }

        /// Whether the components below the prefix match the globs.
        func globsMatch(_ components: [String]) -> Bool {
            let rest: ArraySlice<String> = components.dropFirst(depth)
            guard rest.count >= globs.count else { return false }
            return zip(globs, rest).allSatisfy { $0.matches($1) }
        }
    }

    private(set) var locations: [Location] = []
    private(set) var names: [[Glob]] = []
    /// The most components a name entry has.
    private var deepestName: Int = 0

    /// Expands and resolves the entries; `$TMPDIR` entries are skipped when the variable is unknown.
    init(_ patterns: [PathPattern], home: String, temporary: String?, fileSystem: some FileSystemProbe) {
        for pattern in patterns {
            guard let anchor = pattern.anchor else {
                names.append(pattern.components)
                deepestName = max(deepestName, pattern.components.count)
                continue
            }
            let base: String
            switch anchor {
            case .root: base = "/"
            case .home: base = home
            case .temporary:
                guard let temporary, !temporary.isEmpty else { continue }
                base = temporary
            }
            let literalCount: Int = pattern.components.firstIndex { !$0.isLiteral } ?? pattern.components.count
            let literal: [String] = pattern.components.prefix(literalCount).map(\.pattern)
            let globs: [Glob] = Array(pattern.components.dropFirst(literalCount))
            let written: String = PathTools.normalize(PathTools.join(PathTools.components(base) + literal))
            let resolved: String = PathTools.resolve(written, in: fileSystem)
            locations.append(Location(prefix: written, globs: globs))
            if resolved != written { locations.append(Location(prefix: resolved, globs: globs)) }
        }
    }

    /// The location covering the path (the path is the location or lies below it), if any.
    func location(covering path: String) -> Location? {
        var components: [String]? = nil
        return locations.first { location in
            guard location.isAbove(path) else { return false }
            if location.globs.isEmpty { return true }
            let parts: [String] = components ?? PathTools.components(path)
            components = parts
            return location.globsMatch(parts)
        }
    }

    /// Whether the path ends with the components of a name entry (`.env`, `.claude/settings*.json`).
    func matchesName(_ path: String) -> Bool {
        guard deepestName > 0 else { return false }
        let parts: [String] = PathTools.lastComponents(path, count: deepestName)
        return names.contains { name in
            guard parts.count >= name.count else { return false }
            return zip(name, parts.suffix(name.count)).allSatisfy { $0.matches($1) }
        }
    }

    /// Whether a location or a name entry covers the path.
    func contains(_ path: String) -> Bool {
        location(covering: path) != nil || matchesName(path)
    }

    /// Location prefixes that lie strictly below the path (deleting the path would delete them).
    func locations(below path: String) -> [String] {
        locations.map(\.prefix).filter { $0 != path && PathTools.isInside($0, path) }
    }

    /// Name entries made of a single component, which can be checked against a folder listing.
    var singleNames: [Glob] {
        names.filter { $0.count == 1 }.map { $0[0] }
    }
}
