import Foundation
import TocsinCore

// Called by Claude Code for every hook event (SPEC 3.1). Exit status is always 0: answers go through standard
// output, and an empty output lets Claude Code go on as it would without Tocsin.
//
// --root <folder> keeps Tocsin's files somewhere other than Application Support, for tests and benchmarks.

var arguments: [String] = Array(CommandLine.arguments.dropFirst())
var layout: StorageLayout = .current
if arguments.count >= 2, arguments[0] == "--root" {
    layout = StorageLayout(root: arguments[1])
    arguments.removeFirst(2)
}

switch arguments.first {
case "--version":
    print("tocsin-hook \(Tocsin.version)")
case "--capture" where arguments.count >= 2:
    Capture.run(directory: arguments[1])
case nil:
    let input: Result<Data, HookInput.Failure> = Result { () throws(HookInput.Failure) -> Data in try HookInput.readStandardInput() }
    Hook(layout: layout).handle(input)?.write()
default:
    FileHandle.standardError.write(Data("usage: tocsin-hook [--root <folder>] [--version]\n".utf8))
    exit(2)
}
exit(0)
