import Foundation

/// A storage operation that failed, with the system error.
public struct StorageError: Error, Sendable, Equatable, CustomStringConvertible {
    public let operation: String
    public let path: String
    public let code: Int32

    public var description: String {
        "\(operation) \(path): \(String(cString: strerror(code)))"
    }
}

/// Whole-file writes that readers never see half done: the data goes to a temporary file in the same
/// folder, is flushed to disk, then renamed over the target (SPEC 11). A reader gets the old file or the new one.
public enum AtomicFile {
    /// Writes `data` to `path`, creating missing parent folders (user only). The file is readable by the user only.
    /// A symlink at `path` is replaced by the file, not followed.
    public static func write(_ data: Data, to path: String, permissions: mode_t = 0o600) throws {
        let folder: String = PathTools.parent(of: path)
        try createFolder(folder)
        let temporary: String = folder + "/." + PathTools.lastComponent(path) + ".tmp-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        let descriptor: Int32 = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, permissions)
        guard descriptor >= 0 else { throw StorageError(operation: "create", path: temporary, code: errno) }
        var renamed: Bool = false
        defer {
            if !renamed { unlink(temporary) }
        }
        do {
            try writeAll(data, to: descriptor, path: temporary)
            guard fsync(descriptor) == 0 else { throw StorageError(operation: "flush", path: temporary, code: errno) }
        } catch {
            close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw StorageError(operation: "close", path: temporary, code: errno) }
        guard rename(temporary, path) == 0 else { throw StorageError(operation: "rename", path: path, code: errno) }
        renamed = true
    }

    /// Reads a whole regular file, refusing files over `limit` bytes before reading them.
    public static func read(_ path: String, limit: Int) -> FileRead {
        LocalFileSystem().read(path, limit: limit)
    }

    /// Creates a folder and its missing parents, readable by the user only; existing folders are left alone.
    public static func createFolder(_ path: String) throws {
        var current: String = ""
        for component in PathTools.components(path) {
            current += "/" + component
            if mkdir(current, 0o700) == 0 { continue }
            let failure: Int32 = errno
            var info: stat = stat()
            guard failure == EEXIST, stat(current, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw StorageError(operation: "create folder", path: current, code: failure == EEXIST ? ENOTDIR : failure)
            }
        }
    }

    /// Writes all of `data`, retrying short and interrupted writes.
    static func writeAll(_ data: Data, to descriptor: Int32, path: String) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset: Int = 0
            while offset < buffer.count {
                let written: Int = Darwin.write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw StorageError(operation: "write", path: path, code: errno)
                }
                offset += written
            }
        }
    }
}
