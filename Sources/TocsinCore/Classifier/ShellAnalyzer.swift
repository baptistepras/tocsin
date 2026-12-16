import Foundation

/// Classifies a shell command line: every simple command it contains, the scripts it runs inline
/// (`bash -c`, `eval`, heredocs fed to a shell), and the pipelines between them.
struct ShellAnalyzer {
    let environment: ClassifierEnvironment
    var findings: Findings
    /// How many scripts deep the analysis is: 1 inside a script, 2 inside what that script loads or runs.
    var scriptLevel: Int = 0
    /// False for commands found in strings, which are tried but never read as scripts.
    var readsScripts: Bool = true

    /// Inline scripts (`bash -c` inside `bash -c` …) are followed this deep.
    static let maxDepth: Int = 4
    /// Inside a script, the clock is read every this many commands.
    static let commandsBetweenClockChecks: Int = 64
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    var rules: RuleBook { environment.rules }

    /// The command that actually runs once prefixes such as `sudo` are skipped.
    struct Effective {
        let command: SimpleCommand
        /// Nil when nothing runs (`sudo -l`, `command -v rm`) or the name is dynamic.
        let words: ArraySlice<ShellWord>?
        let name: String?
    }

    /// Classifies a command line; `cwd` is nil once a `cd` to an unknown folder has run.
    /// With a `label` (a script file), culprits start with the label and the line of each command.
    mutating func analyze(source: String, cwd: String?, depth: Int, background: String?, label: String? = nil) {
        let parsed: ParsedCommandLine = ShellParser.parse(source)
        if parsed.isLowConfidence {
            labeled(label, line: nil) { analyzer in
                analyzer.environment.addSmart(SmartRuleCatalog.unparsed, culprit: label == nil ? String(source.prefix(80)) : "",
                                              note: "could not be parsed reliably", into: &analyzer.findings)
                // Lean towards the higher level: any token naming a red command counts
                for token in Set(ShellParser.scanTokens(source)) {
                    for match in analyzer.rules.matchSimpleRules([token], passive: analyzer.environment.scripts?.passiveRules ?? []) where match.rule.level == .red {
                        analyzer.findings.add(RuleMatch(ruleID: match.rule.id, level: .red, culprit: token, note: "found in an unparsed command",
                                                               isLocked: match.rule.locked == true))
                    }
                }
            }
        }
        var currentDirectory: String? = cwd
        var effectives: [Effective] = []
        for (index, command) in parsed.commands.enumerated() {
            // A script's commands count against the time budget
            if scriptLevel > 0, index > 0, index % ShellAnalyzer.commandsBetweenClockChecks == 0, environment.inspection.shouldStop() {
                reportStopped(label ?? "")
                break
            }
            let marker: String? = background ?? (command.isBackground ? "&" : nil)
            let effective: Effective = labeled(label, line: command.line) { analyzer in
                analyzer.analyzeCommand(command, cwd: currentDirectory, depth: depth, background: marker)
            }
            effectives.append(effective)
            if case .to(let next) = directoryChange(effective, cwd: currentDirectory) { currentDirectory = next }
        }
        checkPipesToShell(effectives, label: label)
    }

    /// Runs `body` and, with a label, prefixes the culprits it adds with `label:line`.
    mutating func labeled<Result>(_ label: String?, line: Int?, _ body: (inout ShellAnalyzer) -> Result) -> Result {
        guard let label else { return body(&self) }
        let saved: Findings = findings
        findings = Findings()
        let result: Result = body(&self)
        let produced: Findings = findings
        findings = saved
        let prefix: String = line.map { "\(label):\($0)" } ?? label
        for match in produced.matches {
            let culprit: String = match.culprit.isEmpty ? prefix : prefix + " " + match.culprit
            findings.add(RuleMatch(ruleID: match.ruleID, level: match.level, culprit: culprit, note: match.note, isLocked: match.isLocked))
        }
        if produced.usesSudo { findings.usesSudo = true }
        if produced.runsInBackground { findings.runsInBackground = true }
        return result
    }

    /// Classifies one simple command and returns what it effectively runs.
    mutating func analyzeCommand(_ command: SimpleCommand, cwd: String?, depth: Int, background: String?) -> Effective {
        if let background { markBackground(culprit: background) }
        for redirection in command.redirections {
            checkRedirection(redirection, cwd: cwd)
        }
        var words: ArraySlice<ShellWord> = command.words[...]
        while let first = words.first {
            guard first.isLiteral else {
                environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: first.text,
                                     note: "dynamic command, not analyzable", into: &findings)
                return Effective(command: command, words: nil, name: nil)
            }
            let name: String = CommandPattern.baseName(first.text)
            if checkInlineScript(words, command: command, cwd: cwd, depth: depth) {
                return Effective(command: command, words: words, name: name)
            }
            let texts: [String] = words.map(\.text)
            addSimpleMatches(texts, name: name)
            if name == "kill" { checkKillTargets(Array(texts.dropFirst())) }
            guard let prefix = rules.syntax(name)?.prefix else {
                analyzeArguments(words, name: name, redirections: command.redirections, cwd: cwd, depth: depth)
                return Effective(command: command, words: words, name: name)
            }
            for mark in prefix.marks ?? [] {
                if mark == "sudo" { findings.usesSudo = true }
                if mark == "background" { markBackground(culprit: name) }
            }
            let arguments: CommandArguments = rules.arguments(of: name, Array(texts.dropFirst()))
            let inert: [Glob] = (prefix.inertOptions ?? []).map(Glob.init)
            if !inert.isEmpty, arguments.options.contains(where: { CommandPattern.option($0.word, matchesAny: inert) }) {
                return Effective(command: command, words: nil, name: nil)
            }
            guard let start = innerCommandStart(texts, name: name, prefix: prefix) else {
                return Effective(command: command, words: nil, name: nil)
            }
            let inner: ArraySlice<ShellWord> = words[(words.startIndex + start)...]
            if prefix.runsString == true {
                analyzeInline(inner.map(\.text).joined(separator: " "), isLiteral: inner.allSatisfy(\.isLiteral),
                              culprit: name, cwd: cwd, depth: depth)
                return Effective(command: command, words: nil, name: nil)
            }
            words = inner
        }
        return Effective(command: command, words: nil, name: nil)
    }

    /// Index (in the words) where a prefix's command starts, after its options, assignments and skipped values.
    private func innerCommandStart(_ texts: [String], name: String, prefix: PrefixSyntax) -> Int? {
        let withValue: Set<String> = Set(rules.syntax(name)?.optionsWithValue ?? [])
        var index: Int = 1
        var skipped: Int = 0
        while index < texts.count {
            let text: String = texts[index]
            if text == "--" {
                index += 1
                continue
            }
            if CommandPattern.isOption(text) {
                index += withValue.contains(text) ? 2 : 1
                continue
            }
            if prefix.skipsAssignments == true, ShellAnalyzer.isAssignment(text) {
                index += 1
                continue
            }
            if skipped < (prefix.skipPositionals ?? 0) {
                skipped += 1
                index += 1
                continue
            }
            return index
        }
        return nil
    }

    /// `NAME=value`, as `env` takes it.
    static func isAssignment(_ text: String) -> Bool {
        guard let equal = text.firstIndex(of: "="), equal != text.startIndex else { return false }
        return text[..<equal].unicodeScalars.allSatisfy(\.isIdentifierCharacter)
    }

    /// Simple-rule matches for one command level, after the localhost exception.
    private mutating func addSimpleMatches(_ texts: [String], name: String) {
        var matches: [SimpleRuleMatch] = rules.matchSimpleRules(texts, passive: environment.scripts?.passiveRules ?? [])
        if let localhost = rules.enabledSmartRule(SmartRuleCatalog.localhost),
           rules.parameter("commands", of: localhost.id).contains(name), targetsOnlyLocalhost(texts, name: name) {
            matches.removeAll()
            findings.add(RuleMatch(ruleID: localhost.id, level: localhost.level, culprit: texts.joined(separator: " ")))
        }
        for match in matches {
            findings.add(RuleMatch(ruleID: match.rule.id, level: match.rule.level, culprit: match.culprit, isLocked: match.rule.locked == true))
        }
    }

    /// `kill` with Tocsin's process id or group, or -1 (every process): locked like `pkill Tocsin`.
    private mutating func checkKillTargets(_ arguments: [String]) {
        for target in ShellAnalyzer.killTargets(arguments) {
            guard let number = Int32(target) else { continue }
            let note: String?
            if number == -1 {
                note = "every process, Tocsin included"
            } else if number > 0, environment.processes.isTocsin(pid: number) {
                note = "process \(number) is Tocsin"
            } else if number < -1, environment.processes.isTocsinGroup(-number) {
                note = "process group \(-number) holds Tocsin"
            } else {
                continue
            }
            findings.add(RuleMatch(ruleID: LockedRules.stopTocsin, level: .red, culprit: "kill \(target)", note: note, isLocked: true))
        }
    }

    /// The process ids and groups a `kill` command signals, after its signal option; none for `kill -l`.
    static func killTargets(_ arguments: [String]) -> [String] {
        var rest: ArraySlice<String> = arguments[...]
        guard let first = rest.first else { return [] }
        if ["-l", "-L"].contains(first) { return [] }
        if first == "-s" || first == "-n" {
            rest = rest.dropFirst(2)
        } else if first.hasPrefix("-"), first != "--", first.count > 1 {
            rest = rest.dropFirst()
        }
        if rest.first == "--" { rest = rest.dropFirst() }
        return Array(rest)
    }

    /// Whether every URL a download command names is on this machine (and there is at least one).
    private func targetsOnlyLocalhost(_ texts: [String], name: String) -> Bool {
        let hosts: Set<String> = Set(rules.parameter("hosts", of: SmartRuleCatalog.localhost).map { $0.lowercased() })
        let arguments: CommandArguments = rules.arguments(of: name, Array(texts.dropFirst()))
        var urls: [String] = arguments.positionals.map(\.word)
        for (index, option) in arguments.options.enumerated() where option.word == "--url" {
            let valueIndex: Int = arguments.options[index].index + 1
            if valueIndex < arguments.all.count { urls.append(arguments.all[valueIndex]) }
        }
        for option in arguments.options where option.word.hasPrefix("--url=") {
            urls.append(String(option.word.dropFirst(6)))
        }
        return !urls.isEmpty && urls.allSatisfy { ShellAnalyzer.host(of: $0).map(hosts.contains) ?? false }
    }

    /// The host of a URL or `host:port/path`, lowercased; IPv6 hosts keep their brackets.
    static func host(of url: String) -> String? {
        var rest: Substring = Substring(url)
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        let pathStart: Substring.Index = rest.firstIndex(of: "/") ?? rest.endIndex
        if let at = rest[..<pathStart].lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") { return String(rest[...close]).lowercased() }
        let end: Substring.Index = rest.firstIndex { ":/?#".contains($0) } ?? rest.endIndex
        let host: String = String(rest[..<end]).lowercased()
        return host.isEmpty ? nil : host
    }

    /// Handles `bash -c '…'`, `eval …` and a shell reading a heredoc; true when the words were such a script.
    private mutating func checkInlineScript(_ words: ArraySlice<ShellWord>, command: SimpleCommand, cwd: String?, depth: Int) -> Bool {
        let name: String = CommandPattern.baseName(words.first?.text ?? "")
        if let script = ShellParser.embeddedScript(in: words) {
            analyzeInline(script.source, isLiteral: script.isLiteral, culprit: name, cwd: cwd, depth: depth)
            return true
        }
        guard ShellAnalyzer.shells.contains(name), readsCodeFromStdin(words.map(\.text), name: name) else { return false }
        for redirection in command.redirections {
            if let heredoc = redirection.heredoc {
                analyzeInline(heredoc.body, isLiteral: true, culprit: name, cwd: cwd, depth: depth)
                return true
            }
            if redirection.op == .herestring, let target = redirection.target {
                analyzeInline(target.text, isLiteral: target.isLiteral, culprit: name, cwd: cwd, depth: depth)
                return true
            }
        }
        return false
    }

    /// Classifies code run from a string; dynamic or too deeply nested code is yellow.
    private mutating func analyzeInline(_ source: String, isLiteral: Bool, culprit: String, cwd: String?, depth: Int) {
        guard isLiteral else {
            environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: culprit, note: "dynamic command, not analyzable", into: &findings)
            return
        }
        guard depth < ShellAnalyzer.maxDepth else {
            environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: culprit, note: "nested too deeply, not analyzed", into: &findings)
            return
        }
        analyze(source: source, cwd: cwd, depth: depth + 1, background: nil)
    }

    /// Everything decided from the arguments of the effective command.
    private mutating func analyzeArguments(_ words: ArraySlice<ShellWord>, name: String, redirections: [ShellRedirection], cwd: String?, depth: Int) {
        let texts: [String] = words.map(\.text)
        let argumentWords: [ShellWord] = Array(words.dropFirst())
        let syntax: CommandSyntax? = rules.syntax(name)
        let arguments: CommandArguments = rules.arguments(of: name, Array(texts.dropFirst()))

        if let module = syntax?.moduleOption, let index = arguments.all.firstIndex(of: module), index + 1 < arguments.all.count {
            addSimpleMatches(Array(arguments.all[(index + 1)...]), name: arguments.all[index + 1])
        }
        for option in syntax?.execOptions ?? [] {
            for start in arguments.all.indices where arguments.all[start] == option {
                let end: Int = arguments.all[(start + 1)...].firstIndex { $0 == ";" || $0 == "+" } ?? arguments.all.count
                guard start + 1 < end else { continue }
                let inner: SimpleCommand = SimpleCommand(words: Array(argumentWords[(start + 1)..<end]))
                _ = analyzeCommand(inner, cwd: cwd, depth: depth + 1, background: nil)
            }
        }
        var excluded: Set<Int> = []
        if let syntax {
            excluded = checkWrites(syntax, arguments: arguments, words: argumentWords, cwd: cwd)
        }
        let searchRoots: [Int] = searchRootIndices(syntax?.search, arguments: arguments, excluded: &excluded)
        checkSecretReads(name: name, arguments: arguments, words: argumentWords, excluded: excluded, cwd: cwd)
        checkSecretSearch(texts, name: name, rootIndices: searchRoots, words: argumentWords, cwd: cwd)
        checkLaunchers(words, cwd: cwd, depth: depth)
        inspectScripts(words, redirections: redirections, cwd: cwd, depth: depth)
    }

    /// Write and overwrite targets from the command's syntax entry; returns the indices of script arguments.
    private mutating func checkWrites(_ syntax: CommandSyntax, arguments: CommandArguments, words: [ShellWord], cwd: String?) -> Set<Int> {
        let scriptOptions: [Glob] = (syntax.scriptOptions ?? []).map(Glob.init)
        let hasScriptOption: Bool = arguments.options.contains { option in
            scriptOptions.contains { $0.matches(option.word) || option.word.hasPrefix($0.pattern + "=") }
        }
        var excluded: Set<Int> = []
        if syntax.scriptOptions != nil, !hasScriptOption, let first = arguments.positionals.first {
            excluded.insert(first.index)
        }
        if let condition = syntax.writesWith {
            let globs: [Glob] = condition.map(Glob.init)
            guard arguments.options.contains(where: { CommandPattern.option($0.word, matchesAny: globs) }) else { return excluded }
        }
        for target in targets(syntax.writes ?? [], arguments: arguments, words: words, excluded: excluded) {
            guard let path = expand(target.word, dropping: target.prefix, cwd: cwd) else { continue }
            environment.checkWrite(path, culprit: target.word.text, into: &findings)
        }
        let unless: [Glob] = (syntax.overwriteUnless ?? []).map(Glob.init)
        guard !arguments.options.contains(where: { CommandPattern.option($0.word, matchesAny: unless) }) else { return excluded }
        for target in targets(syntax.overwrites ?? [], arguments: arguments, words: words, excluded: excluded) {
            guard let path = expand(target.word, dropping: target.prefix, cwd: cwd) else { continue }
            let real: String = environment.resolved(path)
            if syntax.intoDirectory == true, environment.fileSystem.kind(of: real) == .directory {
                // cp a b dir/: each source lands inside the folder under its own name
                for source in arguments.positionals.dropLast() {
                    guard let sourcePath = expand(words[source.index], dropping: nil, cwd: cwd) else { continue }
                    let landing: String = path + "/" + PathTools.lastComponent(sourcePath)
                    environment.checkOverwrite(landing, culprit: target.word.text, into: &findings)
                }
            } else {
                environment.checkOverwrite(path, culprit: target.word.text, into: &findings)
            }
        }
        return excluded
    }

    /// The words an argument spec designates, with the text to drop before the path (`of=`, `--output=`).
    private func targets(_ specs: [String], arguments: CommandArguments, words: [ShellWord], excluded: Set<Int>) -> [(word: ShellWord, prefix: String?)] {
        var found: [(word: ShellWord, prefix: String?)] = []
        let positionals: [(index: Int, word: String)] = arguments.positionals
        for spec in specs {
            switch spec {
            case "positionals", "files_after_script":
                found += positionals.filter { !excluded.contains($0.index) }.map { (words[$0.index], nil) }
            case "last_positional":
                if positionals.count >= 2, let last = positionals.last { found.append((words[last.index], nil)) }
            case "positionals_after_first":
                found += positionals.dropFirst().map { (words[$0.index], nil) }
            default:
                if spec.hasPrefix("option:") {
                    let option: String = String(spec.dropFirst(7))
                    for entry in arguments.options {
                        if entry.word == option, entry.index + 1 < words.count {
                            found.append((words[entry.index + 1], nil))
                        } else if option.hasPrefix("--"), entry.word.hasPrefix(option + "=") {
                            found.append((words[entry.index], option + "="))
                        }
                    }
                } else if spec.hasPrefix("assignment:") {
                    let key: String = String(spec.dropFirst(11)) + "="
                    found += positionals.filter { $0.word.hasPrefix(key) }.map { (words[$0.index], key) }
                }
            }
        }
        return found
    }

    /// Indices of the search roots, and the pattern argument added to `excluded` (it is not a path).
    private func searchRootIndices(_ search: SearchSyntax?, arguments: CommandArguments, excluded: inout Set<Int>) -> [Int] {
        guard let search else { return [] }
        switch search.roots {
        case "after_pattern":
            let patternOptions: [String] = search.patternOptions ?? []
            let hasPatternOption: Bool = arguments.options.contains { option in
                patternOptions.contains { option.word == $0 || option.word.hasPrefix($0 + "=") }
            }
            if hasPatternOption { return arguments.positionals.map(\.index) }
            if let pattern = arguments.positionals.first { excluded.insert(pattern.index) }
            return arguments.positionals.dropFirst().map(\.index)
        case "before_expression":
            let leadingOptions: Set<String> = ["-H", "-L", "-P", "-E", "-X", "-d", "-s", "-x"]
            var roots: [Int] = []
            for (index, word) in arguments.all.enumerated() {
                if roots.isEmpty, leadingOptions.contains(word) { continue }
                if word.hasPrefix("-") || word == "(" || word == "!" { break }
                roots.append(index)
            }
            return roots
        default:
            return arguments.positionals.map(\.index)
        }
    }

    /// Red when an argument (or the value after `=` in it) resolves to an existing secret.
    private mutating func checkSecretReads(name: String, arguments: CommandArguments, words: [ShellWord], excluded: Set<Int>, cwd: String?) {
        guard !rules.parameter("ignored_commands", of: SmartRuleCatalog.secretRead).contains(name) else { return }
        for (index, word) in words.enumerated() where !excluded.contains(index) {
            guard let text = expand(word, dropping: nil, cwd: nil, keepRelative: true) else { continue }
            var candidates: [String] = [text]
            if let equal = text.firstIndex(of: "="), !text.hasPrefix("/") {
                let value: String = String(text[text.index(after: equal)...])
                candidates.append(expandTilde(value) ?? value)
            }
            for candidate in candidates where !candidate.isEmpty && !CommandPattern.isOption(candidate) {
                guard let path = absolute(candidate, cwd: cwd) else { continue }
                if environment.isSecret(path, mustExist: true) {
                    environment.addSecretRead(culprit: word.text, into: &findings)
                    break
                }
            }
        }
    }

    /// Yellow "may read secrets" for a recursive search or listing whose root holds a secret.
    private mutating func checkSecretSearch(_ texts: [String], name: String, rootIndices: [Int], words: [ShellWord], cwd: String?) {
        guard rules.enabledSmartRule(SmartRuleCatalog.secretSearch) != nil else { return }
        let patterns: [CommandPattern] = rules.smartPatterns[SmartRuleCatalog.secretSearch]?["search_commands"] ?? []
        guard patterns.contains(where: { rules.match($0, words: texts) != nil }) else { return }
        if rootIndices.isEmpty {
            if let cwd { environment.checkSecretSearch(root: cwd, culprit: name, into: &findings) }
            return
        }
        for index in rootIndices {
            guard let path = expand(words[index], dropping: nil, cwd: cwd) else { continue }
            if environment.isSecret(path, mustExist: true) { continue }  // explicit: already red
            environment.checkSecretSearch(root: path, culprit: words[index].text, into: &findings)
        }
    }

    /// `screen -dm …`, `tmux new -d …`: background, and the command they start is classified too.
    private mutating func checkLaunchers(_ words: ArraySlice<ShellWord>, cwd: String?, depth: Int) {
        let texts: [String] = words.map(\.text)
        for pattern in rules.smartPatterns[SmartRuleCatalog.background]?["launchers"] ?? [] {
            guard let arguments = rules.match(pattern, words: texts) else { continue }
            markBackground(culprit: texts[0])
            let remaining: ArraySlice<(index: Int, word: String)> = arguments.positionals.dropFirst(pattern.positionalCount)
            guard let first = remaining.first else { return }
            let inner: ArraySlice<ShellWord> = words[(words.startIndex + 1 + first.index)...]
            if inner.count == 1, let only = inner.first {
                analyzeInline(only.text, isLiteral: only.isLiteral, culprit: texts[0], cwd: cwd, depth: depth)
            } else {
                _ = analyzeCommand(SimpleCommand(words: Array(inner)), cwd: cwd, depth: depth + 1, background: nil)
            }
            return
        }
    }

    /// Redirections: writes are checked like arguments, `>` onto an existing file is an overwrite, `<` may read a secret.
    private mutating func checkRedirection(_ redirection: ShellRedirection, cwd: String?) {
        guard let target = redirection.target, redirection.heredoc == nil, redirection.op != .herestring,
              let path = expand(target, dropping: nil, cwd: cwd) else { return }
        if redirection.writesFile {
            environment.checkWrite(path, culprit: redirection.op.rawValue + " " + target.text, into: &findings)
            if redirection.truncates {
                environment.checkOverwrite(path, culprit: redirection.op.rawValue + " " + target.text, into: &findings)
            }
        }
        if redirection.readsFile, environment.isSecret(path, mustExist: true) {
            environment.addSecretRead(culprit: target.text, into: &findings)
        }
    }

    /// Records that something runs in the background (yellow; red comes from what runs).
    private mutating func markBackground(culprit: String) {
        findings.runsInBackground = true
        environment.addSmart(SmartRuleCatalog.background, culprit: culprit, into: &findings)
    }

    /// `curl … | sh`, `bash <(curl …)`, `eval "$(curl …)"`: downloaded code run by an interpreter.
    private mutating func checkPipesToShell(_ effectives: [Effective], label: String?) {
        func culprit(_ text: String, line: Int) -> String { label.map { "\($0):\(line) \(text)" } ?? text }
        guard rules.enabledSmartRule(SmartRuleCatalog.pipeToShell) != nil else { return }
        let downloaders: Set<String> = Set(rules.parameter("downloaders", of: SmartRuleCatalog.pipeToShell))
        let interpreters: Set<String> = Set(rules.parameter("interpreters", of: SmartRuleCatalog.pipeToShell))
        let pipelines: [Int: [Effective]] = Dictionary(grouping: effectives.filter { $0.command.pipelineCount > 1 }) { $0.command.pipeline }
        for members in pipelines.values {
            let ordered: [Effective] = members.sorted { $0.command.pipelineIndex < $1.command.pipelineIndex }
            guard let download = ordered.first(where: { $0.name.map(downloaders.contains) ?? false }) else { continue }
            for member in ordered where member.command.pipelineIndex > download.command.pipelineIndex {
                guard let name = member.name, interpreters.contains(name), let words = member.words,
                      readsCodeFromStdin(words.map(\.text), name: name) else { continue }
                environment.addSmart(SmartRuleCatalog.pipeToShell, culprit: culprit("\(download.name ?? "") | \(name)", line: member.command.line), into: &findings)
            }
        }
        for effective in effectives {
            guard let name = effective.name, interpreters.contains(name), let words = effective.words else { continue }
            let candidates: [ShellWord] = Array(words.dropFirst()) + effective.command.redirections.compactMap(\.target)
            for word in candidates where runsDownload(word, downloaders: downloaders) {
                environment.addSmart(SmartRuleCatalog.pipeToShell, culprit: culprit("\(name) \(word.text)", line: effective.command.line), into: &findings)
            }
        }
    }

    /// Whether a word's substitutions run a downloader (`<(curl …)`, `"$(wget -O- …)"`).
    private func runsDownload(_ word: ShellWord, downloaders: Set<String>) -> Bool {
        word.substitutions.contains { source in
            ShellParser.parse(source).commands.contains { command in
                command.words.first.map { downloaders.contains(CommandPattern.baseName($0.text)) } ?? false
            }
        }
    }

    /// Whether an interpreter takes its code from standard input: no script argument (or `-`), and no `-c`/`-e` code.
    private func readsCodeFromStdin(_ texts: [String], name: String) -> Bool {
        guard name != "eval" else { return false }
        for text in texts.dropFirst() {
            if text == "--" { return true }
            if CommandPattern.isOption(text) {
                let inline: Bool = ["-c", "-e", "-E"].contains(text)
                    || (CommandPattern.isShortCluster(text) && (text.contains("c") || text.contains("e")))
                if inline { return false }
                continue
            }
            return text == "-" || text == "/dev/stdin"
        }
        return true
    }

    /// What a command does to the working directory of the commands after it.
    enum DirectoryChange {
        case unchanged
        /// The new directory, or nil when it cannot be known (`cd "$DIR"`, `cd -`).
        case to(String?)
    }

    /// `cd`/`pushd` in a plain sequence move the commands that follow; in a pipeline or subshell they do not.
    private func directoryChange(_ effective: Effective, cwd: String?) -> DirectoryChange {
        guard let name = effective.name, name == "cd" || name == "pushd", let words = effective.words,
              effective.command.pipelineCount == 1, !effective.command.isSubstitution, !effective.command.isBackground else { return .unchanged }
        let arguments: [ShellWord] = words.dropFirst().filter { !CommandPattern.isOption($0.text) }
        guard let target = arguments.first else { return .to(environment.home) }
        if target.text == "-" { return .to(nil) }
        return .to(expand(target, dropping: nil, cwd: cwd))
    }

    /// A word as an absolute path: `~`, `$HOME`, `$TMPDIR` and `$PWD` expanded; nil when it holds anything dynamic.
    func expand(_ word: ShellWord, dropping prefix: String?, cwd: String?, keepRelative: Bool = false) -> String? {
        var text: String = ""
        // An unquoted ~ right after a dropped `name=` prefix: bash expands it (of=~/x), zsh does not; take the cautious reading.
        var tildeAfterPrefix: Bool = false
        let prefixLength: Int = prefix?.count ?? 0
        for part in word.parts {
            switch part {
            case .literal(let value):
                if prefix != nil, text.count <= prefixLength, text.count + value.count > prefixLength {
                    tildeAfterPrefix = value.dropFirst(prefixLength - text.count).first == "~"
                }
                text += value
            case .quoted(let value):
                text += value
            case .parameter(let name):
                switch name {
                case "HOME": text += environment.home
                case "TMPDIR":
                    guard let temporary = environment.temporaryVariable else { return nil }
                    text += temporary
                case "PWD":
                    guard let cwd else { return nil }
                    text += cwd
                default:
                    return nil
                }
            default:
                return nil
            }
        }
        if word.hasLeadingTilde {
            guard let expanded = expandTilde(text) else { return nil }
            text = expanded
        }
        if let prefix, text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            if tildeAfterPrefix {
                guard let expanded = expandTilde(text) else { return nil }
                text = expanded
            }
        }
        if keepRelative { return text }
        return absolute(text, cwd: cwd)
    }

    /// `~` or `~/…` with the home folder in place of the tilde; nil for `~user`.
    private func expandTilde(_ text: String) -> String? {
        if text == "~" { return environment.home }
        if text.hasPrefix("~/") { return environment.home + text.dropFirst() }
        return nil
    }

    /// Makes a path text absolute; a relative path needs a known working directory. A tilde here is literal text.
    private func absolute(_ text: String, cwd: String?) -> String? {
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") { return PathTools.normalize(text) }
        guard let cwd else { return nil }
        return PathTools.normalize(PathTools.absolute(text, from: cwd))
    }
}
