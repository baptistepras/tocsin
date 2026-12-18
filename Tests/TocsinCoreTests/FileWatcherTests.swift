@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// Counts the watcher's calls, from its queue.
private final class Calls: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var count: Int = 0

    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }

    /// Waits up to two seconds for more than `seen` calls.
    func wait(beyond seen: Int) async -> Bool {
        for _ in 0..<200 {
            if value > seen { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

@Suite("Storage: file watching", .serialized)
struct FileWatcherTests {
    private func folder() throws -> String {
        let path: String = PathTools.normalize(NSTemporaryDirectory()) + "/tw-" + UUID().uuidString.prefix(8)
        try AtomicFile.createFolder(path)
        return path
    }

    @Test("A file written in place, replaced by a rename, created or deleted is reported, once per burst")
    func events() async throws {
        let root: String = try folder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let file: String = root + "/settings.json"
        let calls: Calls = Calls()
        let watcher: FileWatcher = FileWatcher(paths: [file, root], queue: DispatchQueue(label: "test.watcher"), delay: 0.3) { calls.add() }
        watcher.start()
        #expect(watcher.watchedCount() == 1)

        // Created: the folder reports it, and the file is watched from then on
        try AtomicFile.write(Data("{}".utf8), to: file, permissions: 0o600)
        #expect(await calls.wait(beyond: 0))
        #expect(watcher.watchedCount() == 2)

        // Replaced by a rename, as Claude Code and Tocsin write it, several times in a row: one call
        var seen: Int = calls.value
        for index in 0..<5 { try AtomicFile.write(Data("{\"n\": \(index)}".utf8), to: file, permissions: 0o600) }
        #expect(await calls.wait(beyond: seen))
        try await Task.sleep(for: .milliseconds(500))
        #expect(calls.value == seen + 1)

        // Written in place, through the new file
        seen = calls.value
        let handle: FileHandle = try #require(FileHandle(forWritingAtPath: file))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(" ".utf8))
        try handle.close()
        #expect(await calls.wait(beyond: seen))

        seen = calls.value
        try FileManager.default.removeItem(atPath: file)
        #expect(await calls.wait(beyond: seen))
        #expect(watcher.watchedCount() == 1)

        watcher.stop()
        seen = calls.value
        try AtomicFile.write(Data("{}".utf8), to: file, permissions: 0o600)
        try await Task.sleep(for: .milliseconds(500))
        #expect(calls.value == seen)
        #expect(watcher.watchedCount() == 0)
    }

    @Test("A fingerprint changes when a file is rewritten or replaced, and is nil when it is missing")
    func fingerprint() throws {
        let root: String = try folder()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let file: String = root + "/hook"
        #expect(FileFingerprint(path: file) == nil)
        try AtomicFile.write(Data("one".utf8), to: file, permissions: 0o755)
        let first: FileFingerprint = try #require(FileFingerprint(path: file))
        #expect(FileFingerprint(path: file) == first)
        try AtomicFile.write(Data("two".utf8), to: file, permissions: 0o755)
        #expect(FileFingerprint(path: file) != first)
    }
}
