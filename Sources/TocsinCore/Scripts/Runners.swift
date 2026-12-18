import Foundation

/// Task runners (SPEC 5.10): Makefile targets, package.json scripts and justfile recipes are shell commands,
/// classified with the main engine. Culprits read `Makefile:12 rm`.
extension ShellAnalyzer {
    /// Targets or recipes run for one command, prerequisites included.
    static let maxTasks: Int = 100
    /// Parent folders searched for a package.json or a justfile.
    private static let maxParentSearch: Int = 32

    /// Classifies what a task runner command runs. False when the command is no task runner, or names a task its file
    /// does not define, so that other detection still applies (`bun run file.ts`).
    mutating func inspectTasks(_ texts: [String], cwd: String?, depth: Int, catalog: ScriptCatalog) -> Bool {
        guard let (runner, match) = catalog.taskRunner(for: texts) else { return false }
        guard case .runs(let request) = match else { return true }
        guard let cwd else { return false }
        let directory: String = request.directory.map { environment.absolute($0, from: cwd) } ?? cwd
        guard let path = projectFile(runner, request: request, directory: directory) else {
            // A Makefile or justfile the same command may write first cannot be read. A package.json is left out:
            // without one, `bun run file.ts` runs a file, which other detection reads.
            if runner.syntax.format != .packageScripts {
                environment.addSmart(SmartRuleCatalog.scriptNotAnalyzed, culprit: request.file ?? runner.syntax.files.last ?? texts[0],
                                     note: "not found, not analyzed", into: &findings)
            }
            return false
        }
        let display: String = environment.display(path)
        // A task file is read again for each command that runs it, since each runs other tasks
        guard let text = readScript(path, display: display, once: false) else { return true }
        scriptLevel += 1
        defer { scriptLevel -= 1 }
        switch runner.syntax.format {
        case .make:
            runMake(text, display: display, request: request, directory: directory, catalog: catalog, depth: depth)
            return true
        case .packageScripts:
            return runPackageScripts(text, display: display, request: request, runner: runner.syntax,
                                     directory: PathTools.parent(of: path), depth: depth)
        case .just:
            return runJust(text, display: display, request: request, directory: PathTools.parent(of: path), catalog: catalog, depth: depth)
        }
    }

    /// The project file: named by an option, else the first of the runner's file names, looking up the folders if allowed.
    private func projectFile(_ runner: CompiledTaskRunner, request: CompiledTaskRunner.Request, directory: String) -> String? {
        let fileSystem: any FileSystemProbe = environment.fileSystem
        if let file = request.file {
            let path: String = environment.absolute(file, from: directory)
            return fileSystem.kind(of: path) == .file ? path : nil
        }
        var folder: String = directory
        for _ in 0..<ShellAnalyzer.maxParentSearch {
            for name in runner.syntax.files {
                let path: String = PathTools.normalize(PathTools.absolute(name, from: folder))
                if fileSystem.kind(of: path) == .file { return ShellAnalyzer.realName(of: path, in: fileSystem) }
            }
            guard runner.syntax.searchParents == true, folder != "/" else { return nil }
            folder = PathTools.parent(of: folder)
        }
        return nil
    }

    /// The path with the name the folder lists, so a case-insensitive disk that found `makefile` shows `Makefile`.
    static func realName(of path: String, in fileSystem: any FileSystemProbe) -> String {
        let folder: String = PathTools.parent(of: path)
        let name: String = PathTools.lastComponent(path)
        let entries: [String] = fileSystem.entries(of: folder)
        guard !entries.contains(name), let real = entries.first(where: { $0.lowercased() == name.lowercased() }) else { return path }
        return PathTools.normalize(PathTools.absolute(real, from: folder))
    }

    /// Classifies one recipe or script line, run by a shell in `directory`, with culprits `file:line …`.
    private mutating func runTaskLine(_ text: String, file: String, line: Int, directory: String, depth: Int) {
        labeled(file, line: line) { analyzer in
            analyzer.analyze(source: text, cwd: directory, depth: depth + 1, background: nil)
        }
    }

    private mutating func runMake(_ text: String, display: String, request: CompiledTaskRunner.Request, directory: String,
                                  catalog: ScriptCatalog, depth: Int) {
        var overrides: [String: String] = [:]
        for (name, value) in request.assignments { overrides[name] = value }
        var makefile: Makefile = Makefile(overrides: overrides, directory: directory)
        let environment: ClassifierEnvironment = environment
        makefile.read(text, file: display) { name in
            let path: String = environment.absolute(name, from: directory)
            guard case .text(let text) = environment.inspection.read(path, in: environment.fileSystem, once: false) else { return nil }
            return (text, environment.display(path))
        }
        reportStopped(display)
        makefile.finishPatterns()
        for command in makefile.parseCommands {
            runTaskLine(command.text, file: command.file, line: command.line, directory: directory, depth: depth)
        }
        let goals: [String] = request.tasks.isEmpty
            ? [makefile.variables[".DEFAULT_GOAL"].map { makefile.expand($0, depth: 0) } ?? makefile.defaultGoal].compactMap { $0 }
            : request.tasks
        var visited: Set<String> = []
        for goal in goals { runMakeTarget(goal, makefile: makefile, directory: directory, depth: depth, visited: &visited) }
    }

    /// Runs a target's prerequisites, then its recipe, as make does; each target once.
    private mutating func runMakeTarget(_ target: String, makefile: Makefile, directory: String, depth: Int, visited: inout Set<String>) {
        guard visited.count < ShellAnalyzer.maxTasks, visited.insert(target).inserted, let (rule, stem) = makefile.rule(for: target) else { return }
        for prerequisite in rule.prerequisites {
            runMakeTarget(prerequisite, makefile: makefile, directory: directory, depth: depth, visited: &visited)
        }
        var automatic: [String: String] = ["@": target, "<": rule.prerequisites.first ?? "", "^": rule.prerequisites.joined(separator: " "),
                                           "+": rule.prerequisites.joined(separator: " ")]
        if let stem { automatic["*"] = stem }
        for line in rule.recipe {
            var command: Substring = Substring(makefile.expand(line.text, automatic: automatic, depth: 0))
            command = command.drop { "@-+ \t".contains($0) }
            runTaskLine(String(command), file: line.file, line: line.line, directory: directory, depth: depth)
        }
    }

    private mutating func runPackageScripts(_ text: String, display: String, request: CompiledTaskRunner.Request, runner: TaskRunnerSyntax,
                                            directory: String, depth: Int) -> Bool {
        guard let task = request.tasks.first,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any], scripts[task] is String else { return false }
        let names: [String] = runner.prePost == true ? ["pre" + task, task, "post" + task] : [task]
        for name in names {
            guard let script = scripts[name] as? String else { continue }
            runTaskLine(script, file: display, line: ShellAnalyzer.lineOfScript(name, in: text), directory: directory, depth: depth)
        }
        return true
    }

    /// Line of a script's key inside the `scripts` object of a package.json; 1 when not found.
    static func lineOfScript(_ name: String, in text: String) -> Int {
        guard let scripts = text.range(of: "\"scripts\"") else { return 1 }
        var search: Substring = text[scripts.upperBound...]
        let key: String = "\"" + name + "\""
        while let found = search.range(of: key) {
            let after: Substring = search[found.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
            if after.hasPrefix(":") {
                return text[..<found.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            }
            search = search[found.upperBound...]
        }
        return 1
    }

    private mutating func runJust(_ text: String, display: String, request: CompiledTaskRunner.Request, directory: String,
                                  catalog: ScriptCatalog, depth: Int) -> Bool {
        var justfile: Justfile = Justfile(text, overrides: request.assignments)
        // One level of imports, merged under the main file's recipes
        for reference in justfile.imports {
            let path: String = environment.absolute(reference.text, from: directory)
            guard case .text(let imported) = environment.inspection.read(path, in: environment.fileSystem, once: false) else { continue }
            justfile.merge(Justfile(imported, overrides: []), file: environment.display(path))
        }
        for command in justfile.commands {
            runTaskLine(command.text, file: display, line: command.line, directory: directory, depth: depth)
        }
        let tasks: [String] = request.tasks.isEmpty ? [justfile.defaultRecipe].compactMap { $0 } : request.tasks
        guard let first = tasks.first, justfile.recipe(named: first) != nil else { return false }
        runJustRecipes(tasks, arguments: request.arguments, justfile: justfile, display: display, directory: directory,
                       catalog: catalog, depth: depth)
        return true
    }

    /// Runs the recipes named on the command line: each takes as many following arguments as it has parameters,
    /// and the arguments left over name more recipes.
    private mutating func runJustRecipes(_ tasks: [String], arguments: [String], justfile: Justfile, display: String, directory: String,
                                         catalog: ScriptCatalog, depth: Int) {
        var queue: [String] = tasks + arguments
        var visited: Set<String> = []
        while !queue.isEmpty {
            let name: String = queue.removeFirst()
            guard let recipe = justfile.recipe(named: name) else { return }
            var values: [String: String?] = [:]
            for parameter in recipe.parameters {
                if parameter.isVariadic {
                    values[parameter.name] = queue.isEmpty ? parameter.defaultValue : queue.joined(separator: " ")
                    queue = []
                } else if !queue.isEmpty {
                    values[parameter.name] = queue.removeFirst()
                } else {
                    values[parameter.name] = parameter.defaultValue
                }
            }
            runJustRecipe(recipe, values: values, justfile: justfile, display: display, directory: directory, catalog: catalog,
                          depth: depth, visited: &visited)
        }
    }

    /// Runs a recipe's dependencies, then its body: line by line in the shell, or as a script with a `#!` line.
    private mutating func runJustRecipe(_ recipe: Justfile.Recipe, values: [String: String?], justfile: Justfile, display: String,
                                        directory: String, catalog: ScriptCatalog, depth: Int, visited: inout Set<String>) {
        guard visited.count < ShellAnalyzer.maxTasks, visited.insert(recipe.name).inserted else { return }
        let display: String = recipe.file ?? display
        for dependency in recipe.dependencies {
            guard let other = justfile.recipe(named: dependency) else { continue }
            let defaults: [String: String?] = Dictionary(other.parameters.map { ($0.name, $0.defaultValue) }) { first, _ in first }
            runJustRecipe(other, values: defaults, justfile: justfile, display: display, directory: directory, catalog: catalog,
                          depth: depth, visited: &visited)
        }
        let body: [Justfile.Line] = recipe.body.map { Justfile.Line(line: $0.line, text: justfile.interpolate($0.text, values: values)) }
        if let first = body.first, first.text.hasPrefix("#!") {
            // Padding keeps the script's line numbers equal to the justfile's
            let source: String = String(repeating: "\n", count: first.line - 1) + body.map(\.text).joined(separator: "\n")
            let shebang: Substring = Substring(first.text + "\n")
            guard let language = catalog.language(ofText: shebang, path: "") ?? catalog.genericLanguage else { return }
            inspectSource(Substring(source), language: language, display: display, directory: nil, catalog: catalog, cwd: directory, depth: depth)
            return
        }
        var index: Int = 0
        while index < body.count {
            let start: Justfile.Line = body[index]
            var text: String = start.text
            while text.hasSuffix("\\"), index + 1 < body.count {
                index += 1
                text += "\n" + body[index].text
            }
            index += 1
            let command: Substring = Substring(text).drop { "@- \t".contains($0) }
            if command.isEmpty || command.hasPrefix("#") { continue }
            runTaskLine(String(command), file: display, line: start.line, directory: directory, depth: depth)
        }
    }
}
