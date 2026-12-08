import Foundation

/// A point in time on the monotonic clock, for bounded waits.
struct Deadline {
    let nanoseconds: UInt64

    init(after seconds: TimeInterval) {
        nanoseconds = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(seconds, 0) * 1_000_000_000)
    }

    /// Milliseconds left, rounded up so a wait never ends early; 0 once passed.
    var remainingMilliseconds: Int32 {
        let now: UInt64 = DispatchTime.now().uptimeNanoseconds
        guard nanoseconds > now else { return 0 }
        return Int32(min((nanoseconds - now + 999_999) / 1_000_000, UInt64(Int32.max)))
    }

    var hasPassed: Bool { DispatchTime.now().uptimeNanoseconds >= nanoseconds }
}

/// Non-blocking Unix domain stream sockets, with every wait bounded by a deadline. No SIGPIPE: a peer that went
/// away is an error, not a signal that would kill the hook.
enum UnixSocket {
    enum Connection {
        case connected(Int32)
        /// No socket file, or nobody listening on it.
        case unreachable
        case timedOut
    }

    enum Read {
        case line(Data)
        /// The peer closed the connection (or it failed) before a full line.
        case closed
        case timedOut
        case tooLong
    }

    /// The `sockaddr_un` for a path, or nil when the path does not fit (103 bytes at most).
    static func address(_ path: String) -> sockaddr_un? {
        var address: sockaddr_un = sockaddr_un()
        let bytes: [UInt8] = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    /// A new stream socket: non-blocking, close-on-exec, no SIGPIPE. -1 on failure.
    static func makeSocket() -> Int32 {
        let descriptor: Int32 = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        configure(descriptor)
        return descriptor
    }

    /// Makes an accepted or new socket non-blocking, close-on-exec and free of SIGPIPE.
    static func configure(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    static func connect(_ path: String, deadline: Deadline) -> Connection {
        guard var address = address(path) else { return .unreachable }
        let descriptor: Int32 = makeSocket()
        guard descriptor >= 0 else { return .unreachable }
        let result: Int32 = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 { return .connected(descriptor) }
        guard errno == EINPROGRESS || errno == EINTR else {
            close(descriptor)
            return .unreachable
        }
        guard wait(descriptor, for: Int16(POLLOUT), until: deadline) else {
            close(descriptor)
            return .timedOut
        }
        var failure: Int32 = 0
        var size: socklen_t = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0 else {
            close(descriptor)
            return .unreachable
        }
        return .connected(descriptor)
    }

    /// Writes all of `data` before the deadline; false if the peer is gone or the time runs out.
    static func write(_ data: Data, to descriptor: Int32, until deadline: Deadline) -> Bool {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
            guard let base = buffer.baseAddress else { return true }
            var offset: Int = 0
            while offset < buffer.count {
                let written: Int = Darwin.write(descriptor, base + offset, buffer.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                guard written < 0, errno == EAGAIN || errno == EINTR else { return false }
                if errno == EAGAIN, !wait(descriptor, for: Int16(POLLOUT), until: deadline) { return false }
            }
            return true
        }
    }

    /// Reads up to the next newline, keeping any bytes after it in `buffer` for the next call.
    static func readLine(from descriptor: Int32, buffer: inout Data, until deadline: Deadline, limit: Int) -> Read {
        var chunk: [UInt8] = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line: Data = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                return .line(Data(line))
            }
            guard buffer.count <= limit else { return .tooLong }
            let count: Int = Darwin.read(descriptor, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                return .closed
            } else if errno == EAGAIN {
                guard wait(descriptor, for: Int16(POLLIN), until: deadline) else { return .timedOut }
            } else if errno != EINTR {
                return .closed
            }
        }
    }

    /// Waits until the socket is ready for `events` (or has failed, which the next call reports); false on timeout.
    static func wait(_ descriptor: Int32, for events: Int16, until deadline: Deadline) -> Bool {
        var entry: pollfd = pollfd(fd: descriptor, events: events, revents: 0)
        while true {
            let ready: Int32 = poll(&entry, 1, deadline.remainingMilliseconds)
            if ready > 0 { return true }
            if ready == 0 || errno != EINTR { return ready != 0 }
            if deadline.hasPassed { return false }
        }
    }
}
