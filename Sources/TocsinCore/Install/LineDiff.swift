import Foundation

/// A line diff in the unified style, with a few lines of context around each change, to show what an install or
/// uninstall changes in a settings file.
public enum LineDiff {
    /// The changed lines prefixed with `-` and `+`, unchanged context with a space, and `…` between distant changes.
    /// Empty when the texts are equal.
    public static func unified(old: String, new: String, context: Int = 2) -> String {
        let a: [Substring] = lines(old)
        let b: [Substring] = lines(new)
        let operations: [(kind: Character, text: Substring)] = diff(a, b)
        let changed: [Int] = operations.indices.filter { operations[$0].kind != " " }
        guard !changed.isEmpty else { return "" }
        var shown: Set<Int> = []
        for index in changed {
            for near in max(0, index - context)...min(operations.count - 1, index + context) { shown.insert(near) }
        }
        var output: String = ""
        var previous: Int?
        for index in shown.sorted() {
            if let previous, index > previous + 1 { output += "…\n" }
            output += "\(operations[index].kind) \(operations[index].text)\n"
            previous = index
        }
        return output
    }

    private static func lines(_ text: String) -> [Substring] {
        var result: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false)
        if result.last == "" { result.removeLast() }
        return result
    }

    /// The longest common subsequence, then the edit script. Settings files are small, so quadratic is fine; above
    /// a few thousand lines, everything is shown as replaced.
    private static func diff(_ a: [Substring], _ b: [Substring]) -> [(kind: Character, text: Substring)] {
        guard a.count * b.count <= 25_000_000 else { return a.map { ("-", $0) } + b.map { ("+", $0) } }
        var lengths: [[Int32]] = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var result: [(kind: Character, text: Substring)] = []
        var i: Int = 0
        var j: Int = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                result.append((" ", a[i]))
                i += 1
                j += 1
            } else if i < a.count, j == b.count || lengths[i + 1][j] >= lengths[i][j + 1] {
                result.append(("-", a[i]))
                i += 1
            } else {
                result.append(("+", b[j]))
                j += 1
            }
        }
        return result
    }
}
