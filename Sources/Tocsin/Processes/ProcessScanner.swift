import Darwin
import Foundation
import TocsinCore

/// Reads the process table and sends signals. Kept behind a protocol so another system can bring its own.
protocol ProcessScanner: Sendable {
    /// This user's processes. Arguments are read only for Claude Code and what runs below it.
    func scan() -> [ProcessSnapshot]
    /// Signals each process, then the group if given; ESRCH (already gone) is not a failure.
    func send(_ signal: Int32, to processes: [ProcessSnapshot], group: Int32?)
}

/// The macOS scanner: `proc_listallpids` and `proc_pidinfo` for the table, `KERN_PROCARGS2` for arguments.
struct DarwinProcessScanner: ProcessScanner {
    func scan() -> [ProcessSnapshot] {
        let user: uid_t = getuid()
        var table: [ProcessSnapshot] = []
        for pid in allPIDs() where pid > 0 {
            var info: proc_bsdinfo = proc_bsdinfo()
            let size: Int32 = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == user else { continue }
            let name: String = withUnsafeBytes(of: info.pbi_comm) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            table.append(ProcessSnapshot(pid: pid, parent: Int32(info.pbi_ppid), group: Int32(info.pbi_pgid), name: name,
                                         started: Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))))
        }
        // Arguments: first the possible Claude Code processes, then everything below the real ones
        for index in table.indices where ProcessFinder.mayBeClaude(name: table[index].name) {
            table[index].arguments = arguments(of: table[index].pid)
        }
        let below: Set<Int32> = Set(ProcessFinder.descendantsOfClaude(in: table).map(\.pid))
        for index in table.indices where below.contains(table[index].pid) {
            table[index].arguments = arguments(of: table[index].pid)
        }
        return table
    }

    func send(_ signal: Int32, to processes: [ProcessSnapshot], group: Int32?) {
        let me: Int32 = getpid()
        for process in processes where process.pid > 1 && process.pid != me {
            kill(process.pid, signal)
        }
        if let group, group > 1, group != getpgrp() { killpg(group, signal) }
    }

    private func allPIDs() -> [pid_t] {
        let estimate: Int32 = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids: [pid_t] = [pid_t](repeating: 0, count: Int(estimate) + 256)
        let count: Int32 = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    /// The argument list: `argc`, the executable path, padding, then `argc` strings.
    private func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer: [UInt8] = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc: Int = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index: Int = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < argc, index < size {
            let start: Int = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }
}
