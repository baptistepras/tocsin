import Foundation

/// Calls back when files or folders change, through kernel vnode events: nothing runs while nothing changes. A
/// folder reports files added, removed or renamed in it; a file reports writes and its replacement. Events close
/// together give one call. The watches are opened again before each call, so a file replaced by a rename stays
/// watched, and a path that does not exist yet is picked up once its folder reports it.
public final class FileWatcher: @unchecked Sendable {
    private let paths: [String]
    private let queue: DispatchQueue
    private let delay: TimeInterval
    private let onChange: @Sendable () -> Void
    // Only touched on `queue`
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?
    private var isStopped: Bool = false

    public init(paths: [String], queue: DispatchQueue, delay: TimeInterval = 0.25, onChange: @escaping @Sendable () -> Void) {
        self.paths = paths
        self.queue = queue
        self.delay = delay
        self.onChange = onChange
    }

    public func start() {
        queue.async { self.watch() }
    }

    public func stop() {
        queue.async {
            self.isStopped = true
            self.pending?.cancel()
            self.cancelSources()
        }
    }

    /// The paths watched right now, for tests.
    func watchedCount() -> Int {
        queue.sync { sources.count }
    }

    private func watch() {
        cancelSources()
        guard !isStopped else { return }
        for path in paths {
            let descriptor: Int32 = open(path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source: DispatchSourceFileSystemObject = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .link, .rename, .delete, .revoke], queue: queue)
            source.setEventHandler { [weak self] in self?.changed() }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            sources.append(source)
        }
    }

    private func changed() {
        pending?.cancel()
        let item: DispatchWorkItem = DispatchWorkItem { [weak self] in
            guard let self, !self.isStopped else { return }
            self.watch()
            self.onChange()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelSources() {
        for source in sources { source.cancel() }
        sources = []
    }

    deinit {
        pending?.cancel()
        for source in sources { source.cancel() }
    }
}

/// What tells a file changed without reading it: its inode, size and modification time; nil when it is missing.
public struct FileFingerprint: Sendable, Equatable {
    let inode: UInt64
    let size: Int64
    let modified: Int
    let modifiedNanoseconds: Int

    public init?(path: String) {
        var info: stat = stat()
        guard stat(path, &info) == 0 else { return nil }
        inode = info.st_ino
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
    }
}
