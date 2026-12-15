import AppKit
import TocsinCore

/// One app per Tocsin folder, held by an exclusive `flock` on `app.lock` until the process ends. A second copy (an
/// `open -n`, or a build started by hand) asks the first to show its window, then quits.
enum SingleInstance {
    /// Posted by a second copy, with the Tocsin folder as object.
    static let showRequest: Notification.Name = Notification.Name(Tocsin.bundleIdentifier + ".show-main-window")

    /// False when another copy holds the lock. When the lock cannot be taken at all, the app runs anyway.
    static func acquire(root: String) -> Bool {
        try? AtomicFile.createFolder(root)
        let descriptor: Int32 = open(root + "/app.lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return true }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return errno != EWOULDBLOCK
        }
        // Left open on purpose: the lock lasts as long as the process
        let pid: Data = Data("\(getpid())\n".utf8)
        _ = ftruncate(descriptor, 0)
        _ = pid.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        return true
    }

    @MainActor
    static func showRunningCopy(root: String) {
        let text: String = (try? String(contentsOfFile: root + "/app.lock", encoding: .utf8)) ?? ""
        if let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           let running = NSRunningApplication(processIdentifier: pid) {
            // macOS 14 only lets an app come forward when the active one yields to it
            NSApplication.shared.yieldActivation(to: running)
        }
        DistributedNotificationCenter.default().postNotificationName(showRequest, object: root, userInfo: nil,
                                                                     deliverImmediately: true)
    }
}
