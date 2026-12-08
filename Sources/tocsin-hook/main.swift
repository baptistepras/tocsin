import Foundation
import TocsinCore

// Skeleton only. With no output and exit code 0, Claude Code treats the call as
// "no decision", so even a stray registration of this stub changes nothing.

let arguments: [String] = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "--version":
    print("tocsin-hook \(Tocsin.version)")
case "--capture" where arguments.count >= 2:
    Capture.run(directory: arguments[1])
default:
    break
}
exit(0)
