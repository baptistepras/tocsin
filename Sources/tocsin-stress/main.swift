import Foundation
import TocsinCore

// One journal writer for the concurrency test in StorageTests. Not shipped.
// Usage: tocsin-stress <logs root> <worker> <lines> <padding bytes>
// Appends red Bash entries whose tool_use_id is "<worker>-<n>", so the test can find every line.

let arguments: [String] = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 4, let worker = Int(arguments[1]), let lines = Int(arguments[2]), let padding = Int(arguments[3]) else {
    FileHandle.standardError.write(Data("usage: tocsin-stress <root> <worker> <lines> <padding>\n".utf8))
    exit(2)
}

let store: JournalStore = JournalStore(layout: StorageLayout(root: arguments[0]), timeZone: TimeZone(identifier: "UTC")!)
let date: Date = Date(timeIntervalSince1970: 1_796_860_800)
let filler: String = String(repeating: Character(UnicodeScalar(UInt8(97 + worker % 26))), count: padding)
var failures: Int = 0
for index in 0..<lines {
    let context: EventContext = EventContext(sessionID: "stress", toolUseID: "\(worker)-\(index)", cwd: "/Users/user/proj")
    var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: "rm -rf build-\(worker)-\(index)", runInBackground: false),
                                           level: .red, project: Project(root: "/Users/user/proj"), context: context, at: date)
    entry.description = filler
    do {
        try store.append(entry)
    } catch {
        failures += 1
        FileHandle.standardError.write(Data("\(error)\n".utf8))
    }
}
exit(failures == 0 ? 0 : 1)
