import Foundation

/// The app's side of the socket: accepts hooks, reads their lines and hands each message to `handler`, on one
/// serial queue. `hello`, `ping` and messages it cannot read are answered here; everything else goes to the handler.
public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCConnection, IPCMessage) -> Void

    public let socketPath: String
    let queue: DispatchQueue
    private let role: String
    private let handler: Handler
    private let onDisconnect: @Sendable (IPCConnection) -> Void

    // Confined to `queue`
    private var listener: DispatchSourceRead?
    private var connections: [Int: IPCConnection] = [:]
    private var lastConnectionID: Int = 0

    public enum StartError: Error, Equatable {
        /// The path does not fit in a socket address (103 bytes at most).
        case pathTooLong
        /// Another server answers on this path, such as a second copy of the app.
        case alreadyRunning
        /// Something other than a socket is at the path; it is left alone.
        case notASocket
        case system(operation: String, code: Int32)
    }

    /// `onDisconnect` runs when a hook's connection closes, so a banner can stop waiting for a hook that is gone.
    public init(socketPath: String, role: String = "app", onDisconnect: @escaping @Sendable (IPCConnection) -> Void = { _ in },
                handler: @escaping Handler) {
        self.socketPath = socketPath
        self.role = role
        self.handler = handler
        self.onDisconnect = onDisconnect
        queue = DispatchQueue(label: "tocsin.ipc-server")
    }

    /// Starts listening, readable by the user only. A stale socket file left by a crash is replaced.
    public func start() throws {
        try queue.sync { try listen() }
    }

    /// Stops listening, closes every connection and removes the socket file. Not to be called from the handler.
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            guard let listener else { return }
            listener.cancel()
            self.listener = nil
            for connection in Array(connections.values) {
                connection.closeNow()
            }
            unlink(socketPath)
        }
    }

    private func listen() throws {
        guard listener == nil else { return }
        guard var address = UnixSocket.address(socketPath) else { throw StartError.pathTooLong }
        try AtomicFile.createFolder(PathTools.parent(of: socketPath))
        var info: stat = stat()
        if lstat(socketPath, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else { throw StartError.notASocket }
            if case .connected(let other) = UnixSocket.connect(socketPath, deadline: Deadline(after: 0.2)) {
                close(other)
                throw StartError.alreadyRunning
            }
            unlink(socketPath)
        }
        let descriptor: Int32 = UnixSocket.makeSocket()
        guard descriptor >= 0 else { throw StartError.system(operation: "socket", code: errno) }
        let bound: Int32 = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let failure: Int32 = errno
            close(descriptor)
            throw StartError.system(operation: "bind", code: failure)
        }
        chmod(socketPath, 0o600)
        guard Darwin.listen(descriptor, 64) == 0 else {
            let failure: Int32 = errno
            close(descriptor)
            unlink(socketPath)
            throw StartError.system(operation: "listen", code: failure)
        }
        let source: DispatchSourceRead = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll(descriptor) }
        source.setCancelHandler { close(descriptor) }
        listener = source
        source.resume()
    }

    private func acceptAll(_ descriptor: Int32) {
        while true {
            let client: Int32 = accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            UnixSocket.configure(client)
            lastConnectionID += 1
            let connection: IPCConnection = IPCConnection(id: lastConnectionID, descriptor: client, server: self)
            connections[connection.id] = connection
            connection.startReading()
        }
    }

    /// One line from a connection, on the queue.
    func receive(_ line: Data, from connection: IPCConnection) {
        guard let message = try? IPCMessage(line: line) else {
            connection.sendNow(.error(id: nil, reason: "not a message"))
            return
        }
        switch message {
        case .hello:
            connection.sendNow(.hello(role: role, version: Tocsin.version))
        case .ping:
            connection.sendNow(.pong)
        case .unknown(let type, let version, let id):
            let reason: String = version == IPCMessage.version ? "unknown message type \(type)" : "unsupported protocol version \(version)"
            connection.sendNow(.error(id: id, reason: reason))
        default:
            handler(connection, message)
        }
    }

    /// A connection closed, on the queue.
    func remove(_ connection: IPCConnection) {
        guard connections.removeValue(forKey: connection.id) != nil else { return }
        onDisconnect(connection)
    }
}

/// One hook connected to the server. Its methods may be called from any thread.
public final class IPCConnection: @unchecked Sendable {
    /// Unique for the server's lifetime.
    public let id: Int
    private let descriptor: Int32
    private weak var server: IPCServer?
    private let queue: DispatchQueue

    // Confined to `queue`
    private var buffer: Data = Data()
    private var source: DispatchSourceRead?
    private var isClosed: Bool = false

    init(id: Int, descriptor: Int32, server: IPCServer) {
        self.id = id
        self.descriptor = descriptor
        self.server = server
        queue = server.queue
    }

    /// Sends a message, such as the `decision` for a request read on this connection.
    public func send(_ message: IPCMessage) {
        queue.async { self.sendNow(message) }
    }

    public func close() {
        queue.async { self.closeNow() }
    }

    func startReading() {
        let source: DispatchSourceRead = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { [descriptor] in Darwin.close(descriptor) }
        self.source = source
        source.resume()
    }

    func sendNow(_ message: IPCMessage) {
        guard !isClosed, let line = try? message.line() else { return }
        // Answers are small; a hook that stopped reading for a second is gone
        if !UnixSocket.write(line, to: descriptor, until: Deadline(after: 1)) { closeNow() }
    }

    func closeNow() {
        guard !isClosed else { return }
        isClosed = true
        source?.cancel()
        source = nil
        server?.remove(self)
    }

    private func readAvailable() {
        var chunk: [UInt8] = [UInt8](repeating: 0, count: 64 << 10)
        var count: Int = Darwin.read(descriptor, &chunk, chunk.count)
        while count < 0 && errno == EINTR {
            count = Darwin.read(descriptor, &chunk, chunk.count)
        }
        if count < 0 {
            if errno != EAGAIN { closeNow() }
            return
        }
        buffer.append(contentsOf: chunk[0..<count])
        while !isClosed, let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line: Data = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { server?.receive(line, from: self) }
        }
        // End of stream (a line cut short is dropped), or a line too long to keep
        if count == 0 || buffer.count > IPCMessage.maxLineBytes { closeNow() }
    }
}
