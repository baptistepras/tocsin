import Foundation

/// Script content inspection (SPEC 5.9): the commands a script runs are classified like direct commands,
/// with culprits such as `train.py:42 rm`.
extension ShellAnalyzer {
    /// A top-level script is level 1; what it loads, sources or runs is level 2 and is not followed further.
    static let maxScriptLevel: Int = 2
    /// Imports followed per file, to bound the work on large projects.
    static let maxImportsPerFile: Int = 50

    /// Reads the script the effective command runs, if any, and classifies what it executes.
    mutating func inspectScripts(_ words: ArraySlice<ShellWord>, redirections: [ShellRedirection], cwd: String?, depth: Int) {
        guard scriptLevel < ShellAnalyzer.maxScriptLevel, depth < ShellAnalyzer.maxDepth, let catalog = environment.scripts else { return }
        let items: [ShellWord] = Array(words)
        let texts: [String] = items.map(\.text)
        let standardInput: (text: String, isLiteral: Bool)? = redirections.lazy.compactMap { redirection -> (String, Bool)? in
            if let heredoc = redirection.heredoc { return (heredoc.body, true) }
            if redirection.op == .herestring, let target = redirection.target { return (target.text, target.isLiteral) }
            return nil
        }.first
        let snapshot: ShellAnalyzer = self
        let paths: [String?] = items.map { snapshot.expand($0, dropping: nil, cwd: cwd) }
        let isFile: (Int) -> Bool = { index in
            paths[index].map { snapshot.environment.fileSystem.kind(of: $0) == .file } ?? false
        }
        guard let target = catalog.target(for: texts, isFile: isFile, hasStandardInput: standardInput != nil) else { return }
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

    /// Reads a script file within the size cap and inspects it. A file run directly without a known language is read as shell,
    /// as the kernel would hand it to `/bin/sh`.
    private mutating func inspectFile(_ path: String, display: String, language: Int?, executedDirectly: Bool, catalog: ScriptCatalog,
                                      cwd: String?, depth: Int) {
        switch environment.fileSystem.read(path, limit: catalog.patterns.maxFileBytes) {
        case .missing:
            return
        case .tooLarge:
            environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "too large, not analyzed", into: &findings)
        case .contents(let data):
            guard let text = ShellAnalyzer.text(of: data) else {
                environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "binary, not analyzable", into: &findings)
                return
            }
            let source: Substring = Substring(text)
            var detected: Int? = language ?? catalog.language(ofText: source, path: path)
            if detected == nil, executedDirectly { detected = catalog.language(id: "shell") }
            guard let detected else { return }
            inspectSource(source, language: detected, display: display, directory: PathTools.parent(of: path), catalog: catalog,
                          cwd: cwd, depth: depth)
        }
    }

    /// The text of a file, or nil when it looks binary (a NUL byte, or invalid UTF-8).
    static func text(of data: Data) -> String? {
        if data.prefix(8192).contains(0) { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Classifies what a script's source runs; `directory` (the script's folder) is needed to follow its imports.
    private mutating func inspectSource(_ source: Substring, language index: Int, display: String, directory: String?,
                                        catalog: ScriptCatalog, cwd: String?, depth: Int) {
        scriptLevel += 1
        defer { scriptLevel -= 1 }
        let language: CompiledLanguage = catalog.languages[index]
        if language.syntax.resolvedKind == .shell {
            analyze(source: String(source), cwd: cwd, depth: depth + 1, background: nil, label: display)
            return
        }
        var scanner: CodeScanner = CodeScanner(source, language: language)
        let extraction: Extraction = CallExtractor(tokens: scanner.scan(), language: language).extract()
        for command in extraction.commands {
            guard let text = command.text else {
                environment.addSmart(SmartRuleCatalog.dynamicCommand, culprit: "\(display):\(command.line) \(command.call)",
                                     note: "dynamic command, not analyzable", into: &findings)
                continue
            }
            labeled(display, line: command.line) { analyzer in
                analyzer.analyze(source: text, cwd: cwd, depth: depth + 1, background: nil)
            }
        }
        guard scriptLevel < ShellAnalyzer.maxScriptLevel, let directory else { return }
        let fileSystem: any FileSystemProbe = environment.fileSystem
        var followed: Set<String> = []
        for reference in extraction.imports {
            guard followed.count < ShellAnalyzer.maxImportsPerFile,
                  let path = catalog.resolve(reference, from: directory, isFile: { fileSystem.kind(of: $0) == .file }),
                  followed.insert(path).inserted else { continue }
            inspectFile(path, display: environment.display(path), language: index, executedDirectly: false, catalog: catalog,
                        cwd: cwd, depth: depth)
        }
    }
}
