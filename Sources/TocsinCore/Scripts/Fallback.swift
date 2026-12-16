/// The generic fallback for languages Tocsin does not know (SPEC 5.10): string literals that would be red as commands
/// are reported yellow, "possible command". Lower confidence, never blocking.
extension ShellAnalyzer {
    /// Strings longer than this are not tried as commands.
    private static let maxPossibleCommandLength: Int = 1000

    mutating func scanStrings(_ source: Substring, language: CompiledLanguage, display: String, cwd: String?, depth: Int) {
        var tried: Set<String> = []
        for token in tokens(source, language: language, display: display) {
            guard case .string(let string) = token.kind else { continue }
            let text: String = string.pieces.map { piece in
                switch piece {
                case .text(let value): value
                case .dynamic: CallExtractor.dynamicWord
                }
            }.joined()
            // A command with arguments: a lone word is too often not a command
            guard text.contains(" "), text.count <= ShellAnalyzer.maxPossibleCommandLength, tried.insert(text).inserted else { continue }
            if tried.count % ShellAnalyzer.commandsBetweenClockChecks == 0, environment.inspection.shouldStop() {
                reportStopped(display)
                return
            }
            var probe: ShellAnalyzer = self
            probe.findings = Findings()
            // Strings are not read as scripts to inspect
            probe.readsScripts = false
            probe.analyze(source: text, cwd: cwd, depth: depth + 1, background: nil)
            guard let red = probe.findings.matches.first(where: { $0.level == .red }) else { continue }
            environment.addSmart(SmartRuleCatalog.possibleCommand, culprit: "\(display):\(token.line) \(red.culprit)",
                                 note: "possible command", into: &findings)
        }
    }
}
