import Darwin

/// The process questions the classifier asks, to tell whether `kill 1234` targets Tocsin. Injectable, so tests and
/// the corpus describe the processes in data.
public protocol ProcessProbe: Sendable {
    /// Whether the process with this id is Tocsin's app.
    func isTocsin(pid: Int32) -> Bool
    /// Whether Tocsin's app is in this process group.
    func isTocsinGroup(_ group: Int32) -> Bool
}

/// The processes running on this Mac, asked through libproc: a few microseconds per process id.
public struct LocalProcesses: ProcessProbe {
    public init() {}

    public func isTocsin(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var buffer: [CChar] = [CChar](repeating: 0, count: 64)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "Tocsin"
    }

    public func isTocsinGroup(_ group: Int32) -> Bool {
        guard group > 0 else { return false }
        let count: Int32 = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), nil, 0)
        guard count > 0 else { return false }
        var pids: [Int32] = [Int32](repeating: 0, count: Int(count) / MemoryLayout<Int32>.size + 8)
        let filled: Int32 = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return pids.prefix(Int(filled) / MemoryLayout<Int32>.size).contains { isTocsin(pid: $0) }
    }
}

/// Processes described in data: Tocsin's process ids and their groups.
public struct FixedProcesses: ProcessProbe {
    let tocsin: [(pid: Int32, group: Int32)]

    public init(tocsin: [(pid: Int32, group: Int32)] = []) {
        self.tocsin = tocsin
    }

    public func isTocsin(pid: Int32) -> Bool {
        tocsin.contains { $0.pid == pid }
    }

    public func isTocsinGroup(_ group: Int32) -> Bool {
        tocsin.contains { $0.group == group }
    }
}
