import Foundation

/// What a path points to, after following symlinks.
public enum FileKind: Sendable, Equatable {
    case file
    case directory
    /// Devices, sockets and the like (`/dev/null`).
    case other
}

/// The result of reading a file.
public enum FileRead: Sendable, Equatable {
    /// Nothing readable there (missing, a folder, or no permission).
    case missing
    /// Larger than the limit asked for; the size is given.
    case tooLarge(Int)
    case contents(Data)
}

/// The few file system questions the classifier asks. Injectable, so tests and the corpus can
/// describe a file system in data instead of touching the disk.
public protocol FileSystemProbe: Sendable {
    /// What the path is, following symlinks, or nil when nothing is there.
    func kind(of path: String) -> FileKind?
    /// The raw target of the path when it is itself a symlink (not followed), else nil.
    func symlinkTarget(of path: String) -> String?
    /// Names directly inside a directory, or an empty list.
    func entries(of directory: String) -> [String]
    /// The contents of a regular file (following symlinks), unless it is larger than `limit` bytes.
    func read(_ path: String, limit: Int) -> FileRead
}

/// The real disk.
public struct LocalFileSystem: FileSystemProbe {
    public init() {}

    /// Uses `stat`, which follows symlinks.
    public func kind(of path: String) -> FileKind? {
        var info: stat = stat()
        guard stat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return .other
        }
    }

    /// Uses `readlink`, which fails for anything but a symlink.
    public func symlinkTarget(of path: String) -> String? {
        var buffer: [CChar] = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length: Int = readlink(path, &buffer, Int(PATH_MAX))
        guard length > 0 else { return nil }
        return String(decoding: buffer[0..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Lists a directory without recursing.
    public func entries(of directory: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    }

    /// Checks the size with `stat` before reading anything.
    public func read(_ path: String, limit: Int) -> FileRead {
        var info: stat = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .missing }
        let size: Int = Int(info.st_size)
        if size > limit { return .tooLarge(size) }
        guard let data = FileManager.default.contents(atPath: path) else { return .missing }
        return data.count > limit ? .tooLarge(data.count) : .contents(data)
    }
}

/// A file system described in data: files, directories and symlinks, all absolute paths.
/// Parents of files are directories implicitly.
public struct VirtualFileSystem: FileSystemProbe {
    public private(set) var files: Set<String>
    public private(set) var directories: Set<String>
    public private(set) var symlinks: [String: String]
    /// Text of the files that have some; other files read as empty.
    public private(set) var contents: [String: String]

    /// Creates the file system; a path ending in `/` in `files` is a directory, and every key of `contents` is a file.
    public init(files: [String] = [], symlinks: [String: String] = [:], contents: [String: String] = [:]) {
        var fileSet: Set<String> = Set(contents.keys)
        var directorySet: Set<String> = ["/"]
        for entry in files {
            if entry.hasSuffix("/") && entry.count > 1 {
                directorySet.insert(String(entry.dropLast()))
            } else {
                fileSet.insert(entry)
            }
        }
        // Every parent of an entry or of a symlink is a directory
        for path in Array(fileSet) + Array(directorySet) + Array(symlinks.keys) {
            var parent: String = PathTools.parent(of: path)
            while parent != "/" {
                directorySet.insert(parent)
                parent = PathTools.parent(of: parent)
            }
        }
        self.files = fileSet
        self.directories = directorySet
        self.symlinks = symlinks
        self.contents = contents
    }

    /// Follows symlinks through the shared resolver, then looks the path up.
    public func kind(of path: String) -> FileKind? {
        let resolved: String = PathTools.resolve(path, in: self)
        if files.contains(resolved) { return .file }
        if directories.contains(resolved) { return .directory }
        if resolved.hasPrefix("/dev/") { return .other }
        return nil
    }

    /// The symlink declared at exactly this path.
    public func symlinkTarget(of path: String) -> String? {
        symlinks[path]
    }

    /// Entries whose parent is the directory (files, directories and symlinks).
    public func entries(of directory: String) -> [String] {
        let resolved: String = PathTools.resolve(directory, in: self)
        let all: [String] = Array(files) + Array(directories) + Array(symlinks.keys)
        return all.filter { $0 != "/" && PathTools.parent(of: $0) == resolved }.map(PathTools.lastComponent)
    }

    /// The declared text of a file, after following symlinks.
    public func read(_ path: String, limit: Int) -> FileRead {
        let resolved: String = PathTools.resolve(path, in: self)
        guard files.contains(resolved) else { return .missing }
        let data: Data = Data((contents[resolved] ?? "").utf8)
        return data.count > limit ? .tooLarge(data.count) : .contents(data)
    }
}

/// Remembers the answers of another file system for the length of one classification, where the same
/// paths and their parents are looked up many times. Reads are not remembered.
final class CachedFileSystem: FileSystemProbe, @unchecked Sendable {
    private let base: any FileSystemProbe
    private let lock: NSLock = NSLock()
    private var kinds: [String: FileKind?] = [:]
    private var links: [String: String?] = [:]
    private var listings: [String: [String]] = [:]
    private var resolutions: [String: String] = [:]

    init(_ base: any FileSystemProbe) {
        self.base = base
    }

    func kind(of path: String) -> FileKind? {
        if let known = lock.withLock({ kinds[path] }) { return known }
        let kind: FileKind? = base.kind(of: path)
        lock.withLock { kinds[path] = kind }
        return kind
    }

    func symlinkTarget(of path: String) -> String? {
        if let known = lock.withLock({ links[path] }) { return known }
        let target: String? = base.symlinkTarget(of: path)
        lock.withLock { links[path] = target }
        return target
    }

    func entries(of directory: String) -> [String] {
        if let known = lock.withLock({ listings[directory] }) { return known }
        let names: [String] = base.entries(of: directory)
        lock.withLock { listings[directory] = names }
        return names
    }

    func read(_ path: String, limit: Int) -> FileRead {
        base.read(path, limit: limit)
    }

    /// `PathTools.resolve` on this file system, remembered.
    func resolve(_ path: String) -> String {
        if let known = lock.withLock({ resolutions[path] }) { return known }
        let resolved: String = PathTools.resolve(path, in: self)
        lock.withLock { resolutions[path] = resolved }
        return resolved
    }
}
