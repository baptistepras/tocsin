import Foundation
import TocsinCore

// Skeleton only. With no output and exit code 0, Claude Code treats the call as
// "no decision", so even a stray registration of this stub changes nothing.

let arguments: [String] = Array(CommandLine.arguments.dropFirst())

if arguments.first == "--version" {
    print("tocsin-hook \(Tocsin.version)")
}
exit(0)
