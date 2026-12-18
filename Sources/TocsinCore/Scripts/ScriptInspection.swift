import Foundation

/// Script content inspection (SPEC 5.9): the commands a script runs are classified like direct commands,
/// with culprits such as `train.py:42 rm`.
extension ShellAnalyzer {
    /// A top-level script is level 1; what it loads, sources or runs is level 2, and so on down to the import depth.
    var maxScriptLevel: Int { environment.inspection.maxScriptLevel }

    /// Reads the script or tasks the effective command runs, if any, and classifies what they execute.
    mutating func inspectScripts(_ words: ArraySlice<ShellWord>, redirections: [ShellRedirection], cwd: String?, depth: Int) {
        guard readsScripts, scriptLevel < maxScriptLevel, let catalog = environment.scripts else { return }
        let items: [ShellWord] = Array(words)
        let texts: [String] = items.map(\.text)
        let snapshot: ShellAnalyzer = self
        let paths: WordPaths = WordPaths(items) { snapshot.expand($0, dropping: nil, cwd: cwd) }
        let isFile: (Int) -> Bool = { index in
            paths[index].map { snapshot.environment.fileSystem.kind(of: $0) == .file } ?? false
        }
        guard depth < ShellAnalyzer.maxDepth else {
            // Scripts run by scripts this deep are not followed: say so when this command runs one
            let runsTasks: Bool = if case .runs = catalog.taskRunner(for: texts)?.1 { true } else { false }
            if runsTasks || catalog.target(for: texts, isFile: isFile, hasStandardInput: false) != nil {
                environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: texts[0], note: "nested too deeply, not analyzed",
                                     into: &findings)
            }
            return
        }
        if inspectTasks(texts, cwd: cwd, depth: depth, catalog: catalog) { return }
        let standardInput: (text: String, isLiteral: Bool)? = redirections.lazy.compactMap { redirection -> (String, Bool)? in
            if let heredoc = redirection.heredoc { return (heredoc.body, true) }
            if redirection.op == .herestring, let target = redirection.target { return (target.text, target.isLiteral) }
            return nil
        }.first
        guard let target = catalog.target(for: texts, isFile: isFile, hasStandardInput: standardInput != nil) else {
            // A script that does not exist yet, such as one the same command writes first, cannot be read: say so
            if case .file(let index, _) = catalog.target(for: texts, isFile: { _ in true }, hasStandardInput: false),
               let path = paths[index], environment.fileSystem.kind(of: path) == nil,
               catalog.language(ofText: "", path: path) != nil || (index == 0 && texts[0].hasPrefix(".")) {
                environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: texts[index], note: "not found, not analyzed",
                                     into: &findings)
                return
            }
            inspectScriptRuleFile(texts, paths: paths, isFile: isFile, catalog: catalog, cwd: cwd, depth: depth)
            return
        }
        switch target {
        case .file(let index, let language):
            guard let path = paths[index] else { return }
            inspectFile(path, display: texts[index], language: language, executedDirectly: index == 0, catalog: catalog,
                        cwd: cwd, depth: depth)
        case .inline(let index, let language, let origin):
            let word: ShellWord = items[index]
            guard word.isLiteral else {
                environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: origin, note: "dynamic command, not analyzable", into: &findings)
                return
            }
            inspectSource(Substring(word.text), language: language, display: origin, directory: nil, catalog: catalog, cwd: cwd, depth: depth)
        case .standardInput(let language, let origin):
            guard let standardInput else { return }
            guard standardInput.isLiteral else {
                environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: origin, note: "dynamic command, not analyzable", into: &findings)
                return
            }
            inspectSource(Substring(standardInput.text), language: language, display: origin, directory: nil, catalog: catalog,
                          cwd: cwd, depth: depth)
        }
    }

    /// For commands a `script_rules` rule matches (`torchrun train.py`), inspects a file argument: the first one in a
    /// known language, else the first one with the generic reader.
    private mutating func inspectScriptRuleFile(_ texts: [String], paths: WordPaths, isFile: (Int) -> Bool, catalog: ScriptCatalog,
                                                cwd: String?, depth: Int) {
        guard !catalog.scriptRules.isEmpty, texts.count > 1, rules.mayMatch(texts[0], ruleIDs: catalog.scriptRules),
              rules.matchSimpleRules(texts, passive: catalog.passiveRules).contains(where: { match in catalog.scriptRules.contains { $0.matches(match.rule.id) } })
        else { return }
        let files: [Int] = (1..<texts.count).filter { !texts[$0].hasPrefix("-") && isFile($0) }
        let known: Int? = files.first { index in paths[index].flatMap { catalog.language(ofText: "", path: $0) } != nil }
        guard let index = known ?? files.first, let path = paths[index] else { return }
        inspectFile(path, display: texts[index], language: nil, executedDirectly: false, catalog: catalog, cwd: cwd, depth: depth)
    }

    /// A script's text within the size cap and the command's budgets; nil when missing, too large, binary, read before
    /// (with `once`) or past a budget. Too large, binary and past a budget are reported.
    mutating func readScript(_ path: String, display: String, once: Bool) -> String? {
        switch environment.inspection.read(path, in: environment.fileSystem, once: once) {
        case .text(let text):
            return text
        case .missing, .alreadyRead:
            return nil
        case .tooLarge:
            environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "too large, not analyzed", into: &findings)
            return nil
        case .binary:
            environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "binary, not analyzable", into: &findings)
            return nil
        case .stopped:
            reportStopped(display)
            return nil
        }
    }

    /// Once a budget stops reading, says so once per command, naming the file where reading stopped.
    mutating func reportStopped(_ display: String) {
        let budget: InspectionBudget = environment.inspection
        guard budget.isExhausted, !budget.isReported else { return }
        budget.isReported = true
        environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "not fully analyzed", into: &findings)
    }

    /// Splits source into tokens, stopping early when the time budget runs out (reported).
    mutating func tokens(_ source: Substring, language: CompiledLanguage, display: String) -> [CodeToken] {
        let budget: InspectionBudget = environment.inspection
        var scanner: CodeScanner = CodeScanner(source, language: language, shouldStop: { budget.shouldStop() })
        let tokens: [CodeToken] = scanner.scan()
        if scanner.wasStopped { reportStopped(display) }
        return tokens
    }

    /// Reads a script file and inspects it. A notebook is read as one whatever runs it. Without a known language,
    /// a file run directly and without `#!` is shell, as the kernel hands it to `/bin/sh`; any other goes to the generic reader.
    private mutating func inspectFile(_ path: String, display: String, language: Int?, executedDirectly: Bool, catalog: ScriptCatalog,
                                      cwd: String?, depth: Int) {
        guard let text = readScript(path, display: display, once: true) else { return }
        let source: Substring = Substring(text)
        var detected: Int? = language ?? catalog.language(ofText: source, path: path)
        if let byExtension = catalog.language(ofText: "", path: path), catalog.languages[byExtension].syntax.resolvedKind == .notebook {
            detected = byExtension
        }
        if detected == nil {
            detected = executedDirectly && !source.hasPrefix("#!") ? catalog.language(id: "shell") : catalog.genericLanguage
        }
        guard let detected else { return }
        inspectSource(source, language: detected, display: display, directory: PathTools.parent(of: path), catalog: catalog,
                      cwd: cwd, depth: depth)
    }

    /// The text of a file, or nil when it looks binary (a NUL byte, or invalid UTF-8).
    static func text(of data: Data) -> String? {
        if data.prefix(8192).contains(0) { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Classifies what a script's source runs, one script level down; `directory` (the script's folder) is needed to follow imports.
    mutating func inspectSource(_ source: Substring, language index: Int, display: String, directory: String?,
                                catalog: ScriptCatalog, cwd: String?, depth: Int) {
        scriptLevel += 1
        defer { scriptLevel -= 1 }
        let language: CompiledLanguage = catalog.languages[index]
        switch language.syntax.resolvedKind {
        case .shell:
            analyze(source: String(source), cwd: cwd, depth: depth + 1, background: nil, label: display)
        case .code:
            inspectCode(source, language: index, display: display, directory: directory, catalog: catalog, cwd: cwd, depth: depth)
        case .notebook:
            guard let syntax = language.syntax.notebook else { return }
            inspectNotebook(source, syntax: syntax, display: display, directory: directory, catalog: catalog, cwd: cwd, depth: depth)
        case .generic:
            scanStrings(source, language: language, display: display, cwd: cwd, depth: depth)
        }
    }

    /// Classifies the commands, native file operations and imports found in code, at the current script level.
    mutating func inspectCode(_ source: Substring, language index: Int, display: String, directory: String?,
                              catalog: ScriptCatalog, cwd: String?, depth: Int) {
        let language: CompiledLanguage = catalog.languages[index]
        let budget: InspectionBudget = environment.inspection
        let extraction: Extraction = CallExtractor(tokens: tokens(source, language: language, display: display), language: language)
            .extract { budget.shouldStop() }
        if extraction.wasStopped { reportStopped(display) }
        for (index, command) in extraction.commands.enumerated() {
            // Thousands of extracted calls take as long to analyze as the file took to read
            if index > 0, index % ShellAnalyzer.commandsBetweenClockChecks == 0, budget.shouldStop() {
                reportStopped(display)
                break
            }
            guard let text = command.text else {
                environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: "\(display):\(command.line) \(command.call)",
                                     note: "dynamic command, not analyzable", into: &findings)
                continue
            }
            labeled(display, line: command.line) { analyzer in
                analyzer.analyze(source: text, cwd: cwd, depth: depth + 1, background: nil)
            }
        }
        for operation in extraction.fileOperations {
            environment.addSmart(SmartRuleCatalog.nativeFileOperations, culprit: "\(display):\(operation.line) \(operation.call)",
                                 note: "native file operation", into: &findings)
        }
        guard readsScripts, scriptLevel < maxScriptLevel, let directory else { return }
        let fileSystem: any FileSystemProbe = environment.fileSystem
        for reference in extraction.imports {
            guard !environment.inspection.isExhausted else { return }
            guard let path = catalog.resolve(reference, from: directory, isFile: { fileSystem.kind(of: $0) == .file }) else { continue }
            inspectFile(path, display: environment.display(path), language: index, executedDirectly: false, catalog: catalog,
                        cwd: cwd, depth: depth)
        }
    }
}

/// The absolute path each word of a command names, worked out only when asked for.
final class WordPaths {
    private let words: [ShellWord]
    private let expand: (ShellWord) -> String?
    private var known: [Int: String?] = [:]

    init(_ words: [ShellWord], expand: @escaping (ShellWord) -> String?) {
        self.words = words
        self.expand = expand
    }

    subscript(index: Int) -> String? {
        if let path = known[index] { return path }
        let path: String? = expand(words[index])
        known[index] = path
        return path
    }
}
