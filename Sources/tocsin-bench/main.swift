import Foundation
import TocsinCore

// Times the classifier on the real disk, for scripts/bench_inspect.py. Not shipped.
// Reads {"cwd", "home", "tmpdir", "runs", "commands": [...], "unlimited"} on standard input and prints one JSON object.
// With "unlimited": true, script inspection has no budget and follows imports to any depth.

struct Request: Decodable {
    let cwd: String
    let home: String
    let tmpdir: String?
    let runs: Int
    let commands: [String]
    let unlimited: Bool?
}

struct Timing: Encodable {
    let command: String
    /// The first classification, which also loads the script patterns when a script is involved.
    let firstMs: Double
    let medianMs: Double
    let p95Ms: Double
    let level: String
    let matches: [String]

    enum CodingKeys: String, CodingKey {
        case command, level, matches
        case firstMs = "first_ms"
        case medianMs = "median_ms"
        case p95Ms = "p95_ms"
    }
}

struct Report: Encodable {
    let rulesLoadMs: Double
    let timings: [Timing]

    enum CodingKeys: String, CodingKey {
        case timings
        case rulesLoadMs = "rules_load_ms"
    }
}

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

let input: Data = FileHandle.standardInput.readDataToEndOfFile()
guard let request = try? JSONDecoder().decode(Request.self, from: input) else {
    FileHandle.standardError.write(Data("tocsin-bench: expected a JSON request on standard input\n".utf8))
    exit(2)
}
let clock: ContinuousClock = ContinuousClock()
var rules: RuleBook? = nil
let rulesLoad: Duration = clock.measure { rules = try? RuleBook.loadDefaults() }
guard let rules else {
    FileHandle.standardError.write(Data("tocsin-bench: the default rules do not load\n".utf8))
    exit(2)
}
var limited: RuleBook = rules
if request.unlimited == true {
    var ruleSet: RuleSet = rules.ruleSet
    ruleSet.scriptInspection = ScriptInspectionLimits(importDepth: nil, timeBudgetMilliseconds: 0, totalBytes: 0, maxFiles: 0, maxFileBytes: 0)
    limited = (try? RuleBook(ruleSet)) ?? rules
}
let classifier: Classifier = Classifier(rules: limited)
let context: ClassificationContext = ClassificationContext(cwd: request.cwd, home: request.home, temporaryDirectory: request.tmpdir)
var timings: [Timing] = []
for command in request.commands {
    var result: Classification? = nil
    let first: Duration = clock.measure { result = classifier.classify(command: command, context: context) }
    var samples: [Double] = []
    for _ in 0..<max(request.runs, 1) {
        samples.append(milliseconds(clock.measure { result = classifier.classify(command: command, context: context) }))
    }
    samples.sort()
    let p95: Double = samples[min(samples.count - 1, Int(Double(samples.count) * 0.95))]
    timings.append(Timing(command: command, firstMs: milliseconds(first), medianMs: samples[samples.count / 2], p95Ms: p95,
                          level: result.map { "\($0.level)" } ?? "?",
                          matches: result?.matches.map { "\($0.ruleID)[\($0.culprit)]" } ?? []))
}
let encoder: JSONEncoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let output: Data = (try? encoder.encode(Report(rulesLoadMs: milliseconds(rulesLoad), timings: timings))) ?? Data()
FileHandle.standardOutput.write(output)
FileHandle.standardOutput.write(Data("\n".utf8))
