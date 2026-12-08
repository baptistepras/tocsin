import Foundation

/// Jupyter notebooks (SPEC 5.10): code cells are read in the kernel's language, and shell magics (`!cmd`, `%%bash`)
/// with the shell engine. Culprits read `analysis.ipynb cell 4:2 rm`.
extension ShellAnalyzer {
    mutating func inspectNotebook(_ text: Substring, syntax: NotebookSyntax, display: String, directory: String?,
                                  catalog: ScriptCatalog, cwd: String?, depth: Int) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: display, note: "not a readable notebook", into: &findings)
            return
        }
        let cells: [[String: Any]] = (object["cells"] as? [[String: Any]])
            ?? ((object["worksheets"] as? [[String: Any]])?.first?["cells"] as? [[String: Any]]) ?? []
        let kernel: Int? = ShellAnalyzer.kernelLanguage(object, syntax: syntax, catalog: catalog)
        for (index, cell) in cells.enumerated() where cell["cell_type"] as? String == "code" {
            let source: String
            if let lines = (cell["source"] ?? cell["input"]) as? [String] {
                source = lines.joined()
            } else {
                source = (cell["source"] ?? cell["input"]) as? String ?? ""
            }
            inspectCell(source, syntax: syntax, kernel: kernel, display: "\(display) cell \(index + 1)", directory: directory,
                        catalog: catalog, cwd: cwd, depth: depth)
        }
    }

    /// The language of the notebook's kernel, by id or name; the generic reader when Tocsin does not know it.
    private static func kernelLanguage(_ notebook: [String: Any], syntax: NotebookSyntax, catalog: ScriptCatalog) -> Int? {
        let metadata: [String: Any] = notebook["metadata"] as? [String: Any] ?? [:]
        let name: String = (metadata["kernelspec"] as? [String: Any])?["language"] as? String
            ?? (metadata["language_info"] as? [String: Any])?["name"] as? String
            ?? syntax.defaultLanguage
        let lowered: String = name.lowercased()
        let found: Int? = catalog.languages.firstIndex { language in
            language.syntax.resolvedKind == .code && (language.syntax.id == lowered || language.syntax.name.lowercased() == lowered)
        }
        return found ?? catalog.genericLanguage
    }

    /// One code cell: a shell cell, or kernel code whose shell lines are taken out (and kept blank, for line numbers).
    private mutating func inspectCell(_ source: String, syntax: NotebookSyntax, kernel: Int?, display: String, directory: String?,
                                      catalog: ScriptCatalog, cwd: String?, depth: Int) {
        var lines: [String] = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first else { return }
        let opening: String = first.trimmingCharacters(in: .whitespaces)
        if opening.hasPrefix("%%") {
            let magic: String = opening.split(separator: " ").prefix(2).joined(separator: " ")
            if syntax.shellCellMagics.contains(where: { opening == $0 || opening.hasPrefix($0 + " ") || magic == $0 }) {
                analyze(source: "\n" + lines.dropFirst().joined(separator: "\n"), cwd: cwd, depth: depth + 1, background: nil, label: display)
                return
            }
            // Another language (`%%javascript`) or plain text (`%%writefile`): not kernel code
            guard syntax.codeCellMagics.contains(where: { opening == $0 || opening.hasPrefix($0 + " ") }) else { return }
            lines[0] = ""
        }
        var shellLines: [(line: Int, text: String)] = []
        for (index, line) in lines.enumerated() {
            guard let command = ShellAnalyzer.magicCommand(line, syntax: syntax) else { continue }
            lines[index] = ""
            if !command.isEmpty { shellLines.append((index + 1, command)) }
        }
        for (line, text) in shellLines {
            labeled(display, line: line) { analyzer in
                analyzer.analyze(source: text, cwd: cwd, depth: depth + 1, background: nil)
            }
        }
        guard let kernel else { return }
        inspectCode(Substring(lines.joined(separator: "\n")), language: kernel, display: display, directory: directory,
                    catalog: catalog, cwd: cwd, depth: depth)
    }

    /// The shell command of a magic line (`!ls`, `files = !ls`, `%pip install x`); empty for other magics, nil for code.
    private static func magicCommand(_ line: String, syntax: NotebookSyntax) -> String? {
        var text: Substring = Substring(line).drop { $0 == " " || $0 == "\t" }
        // `name = !cmd` captures the output of a shell command
        let name: Substring = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        if !name.isEmpty {
            let after: Substring = text.dropFirst(name.count).drop { $0 == " " }
            if after.hasPrefix("="), !after.hasPrefix("==") {
                let value: Substring = after.dropFirst().drop { $0 == " " }
                if value.hasPrefix("!") || value.hasPrefix("%") { text = value }
            }
        }
        for prefix in syntax.shellLineMagics.sorted(by: { $0.count > $1.count }) where text.hasPrefix(prefix) {
            let rest: Substring = text.dropFirst(prefix.count)
            // `%system` must end there; `!` may be glued to the command
            if prefix.first == "%", let next = rest.first, next != " " && next != "\t" { continue }
            return rest.trimmingCharacters(in: .whitespaces)
        }
        guard text.hasPrefix("%") else { return nil }
        for magic in syntax.commandLineMagics {
            let rest: Substring = text.dropFirst(magic.count)
            if text.hasPrefix(magic), rest.isEmpty || rest.first == " " { return String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }
}
