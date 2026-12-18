@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let project: String = "/Users/user/proj"

/// A file of `Tests/fixtures/scripts`.
private func fixture(_ name: String) throws -> String {
    let tests: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: tests.appendingPathComponent("fixtures/scripts/" + name), encoding: .utf8)
}

/// Line (from 1) of the first line containing `needle`.
private func line(of needle: String, in text: String) -> Int {
    let lines: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false)
    return (lines.firstIndex { $0.contains(needle) } ?? -1) + 1
}

/// Classifies a command in the project, with files given by name (relative to the project) and content.
private func classify(_ command: String, files: [String: String], rules: RuleBook? = nil) throws -> Classification {
    var contents: [String: String] = [:]
    for (name, text) in files { contents[name.hasPrefix("/") ? name : project + "/" + name] = text }
    let disk: VirtualFileSystem = VirtualFileSystem(files: [project + "/.git/"], contents: contents)
    let classifier: Classifier = Classifier(rules: try rules ?? RuleBook.loadDefaults(), fileSystem: disk, clock: FrozenClock())
    let context: ClassificationContext = ClassificationContext(cwd: project, home: "/Users/user", temporaryDirectory: "/var/folders/ab/T/")
    return classifier.classify(command: command, context: context)
}

private func summary(_ result: Classification) -> String {
    result.matches.map { "\($0.ruleID)[\($0.culprit)]" }.joined(separator: ", ")
}

private func has(_ result: Classification, _ rule: String, _ culprit: String) -> Bool {
    result.matches.contains { $0.ruleID == rule && $0.culprit == culprit }
}

@Suite("Task runners: make")
struct MakeTests {
    private let makefile: String
    private let files: [String: String]

    init() throws {
        makefile = try fixture("Makefile")
        files = ["Makefile": makefile, "config.mk": try fixture("config.mk"), "src/app.c": "int main(void) { return 0; }\n",
                 "sub/Makefile": "clean:\n\trm -rf out\n"]
    }

    @Test("The default goal runs with its prerequisites")
    func defaultGoal() throws {
        let result: Classification = try classify("make", files: files)
        #expect(result.level == .yellow, "\(summary(result))")
        #expect(result.matches.contains { $0.culprit.hasPrefix("Makefile:\(line(of: "$(PYTHON) -m", in: makefile)) ") }, "\(summary(result))")
        #expect(!result.matched("git.push"))
    }

    @Test("Recipe lines are classified with their file and line")
    func recipes() throws {
        let clean: Classification = try classify("make clean", files: files)
        #expect(has(clean, "fs.rm", "Makefile:\(line(of: "$(RM) -r", in: makefile)) rm"), "\(summary(clean))")

        let deploy: Classification = try classify("make deploy", files: files)
        #expect(has(deploy, "git.push", "Makefile:\(line(of: "git push $(REMOTE)", in: makefile)) git push"), "\(summary(deploy))")
        #expect(deploy.matches.contains { $0.ruleID == "git.tag" && $0.culprit.hasPrefix("Makefile:\(line(of: "git tag v1", in: makefile)) ") },
                "a continued line keeps the line it starts on")

        let install: Classification = try classify("make install", files: files)
        #expect(install.matches.contains { $0.ruleID == SmartRuleCatalog.outsideProject && $0.culprit.hasPrefix("config.mk:4 ") },
                "\(summary(install))")

        let wipe: Classification = try classify("make wipe", files: files)
        #expect(wipe.matches.contains { $0.ruleID == SmartRuleCatalog.outsideProject && $0.culprit.hasPrefix("Makefile:") },
                "$(HOME) reaches the shell as $HOME: \(summary(wipe))")
    }

    @Test("Command-line variables, dry runs, other folders and files")
    func options() throws {
        #expect(try classify("make REMOTE=upstream deploy", files: files).matched("git.push"))
        for command in ["make -n deploy", "make -sn deploy", "make --dry-run deploy", "make missing", "make -q deploy"] {
            let result: Classification = try classify(command, files: files)
            #expect(!result.matched("git.push"), "\(command): \(summary(result))")
            #expect(!result.matched("fs.rm"))
        }
        let other: Classification = try classify("make -C sub clean", files: files)
        #expect(has(other, "fs.rm", "sub/Makefile:2 rm"), "\(summary(other))")
        let named: Classification = try classify("make -f config.mk install", files: files)
        #expect(named.matched(SmartRuleCatalog.outsideProject), "\(summary(named))")
        let nested: Classification = try classify("cd sub && make clean", files: files)
        #expect(has(nested, "fs.rm", "sub/Makefile:2 rm"), "\(summary(nested))")
    }

    @Test("Expansion follows make: variables, $$, shell functions, unknown values")
    func expansion() {
        var parsed: Makefile = Makefile(overrides: ["B": "x"], directory: "/p")
        parsed.read("A = 1\nB = 2\nC := $(A)$$HOME\nD = $(shell date)\nE = $(wildcard *.c)\nF ?= f\nF ?= g\nG = a\nG += b\n",
                    file: "Makefile") { _ in nil }
        #expect(parsed.expand("$(A) $(B) $(C) $(D) $(E) $(F) $(G) $(H) ${A} $$x $(CURDIR) $(SRC:.c=.o)", depth: 0)
                == "1 x 1$HOME $(date) $DYNAMIC f a b ${H} 1 $x /p $DYNAMIC")
        #expect(parsed.defaultGoal == nil)

        var bomb: Makefile = Makefile(overrides: [:], directory: "/p")
        let names: [String] = (0..<12).map { "V\($0)" }
        let definitions: String = names.indices.dropLast().map { "\(names[$0]) = " + String(repeating: "$(\(names[$0 + 1]))", count: 10) }
            .joined(separator: "\n")
        bomb.read(definitions + "\nV11 = x\n", file: "Makefile") { _ in nil }
        let clock: ContinuousClock = ContinuousClock()
        let elapsed: Duration = clock.measure { _ = bomb.expand("$(V0)", depth: 0) }
        #expect(elapsed < .seconds(1), "expansion is bounded: \(elapsed)")

        var rules: Makefile = Makefile(overrides: [:], directory: "/p")
        rules.read(".PHONY: a\n%.o: %.c\n\tcc -c $< -o $@\nall: x.o\n\techo done\ntarget: VAR = 1\n", file: "Makefile") { _ in nil }
        rules.finishPatterns()
        #expect(rules.defaultGoal == "all")
        let pattern = rules.rule(for: "x.o")
        #expect(pattern?.1 == "x")
        #expect(pattern?.0.prerequisites == ["x.c"])
        #expect(rules.rule(for: "target") == nil)
    }
}

@Suite("Task runners: package.json")
struct PackageScriptTests {
    private let files: [String: String]

    init() throws {
        let package: String = try fixture("package.json")
        files = ["package.json": package, "web/package.json": package,
                 "tool.ts": "import { execSync } from 'child_process';\nexecSync('git push');\n"]
    }

    @Test("A script runs with its pre and post scripts")
    func prePost() throws {
        let result: Classification = try classify("npm run deploy", files: files)
        #expect(has(result, "git.push", "package.json:7 git push"), "\(summary(result))")
        #expect(has(result, "fs.rm", "package.json:8 rm"), "\(summary(result))")
    }

    @Test("Every package manager's spelling", arguments: ["npm run clean", "npm run-script clean", "yarn clean", "yarn run clean",
                                                          "pnpm clean", "pnpm run clean", "bun run clean", "bun clean"])
    func spellings(_ command: String) throws {
        let result: Classification = try classify(command, files: files)
        #expect(has(result, "fs.rm", "package.json:11 rm"), "\(summary(result))")
    }

    @Test("Named scripts, other folders, and what is not a script")
    func others() throws {
        let test: Classification = try classify("npm test", files: files)
        #expect(test.level == .normal, "\(summary(test))")
        #expect(try classify("npm --prefix web run clean", files: files).matches.contains { $0.culprit == "web/package.json:11 rm" })
        for command in ["npm run", "bun test", "yarn add lodash", "npm run missing"] {
            let result: Classification = try classify(command, files: files)
            #expect(!result.matches.contains { $0.culprit.hasPrefix("package.json") }, "\(command): \(summary(result))")
        }
        let file: Classification = try classify("bun run tool.ts", files: files)
        #expect(has(file, "git.push", "tool.ts:2 git push"), "not a script name: the file runs. \(summary(file))")
    }

    @Test("Line numbers of script keys")
    func lines() {
        let text: String = "{\n  \"build\": \"x\",\n  \"scripts\": {\n    \"test\" : \"a\",\n    \"build\":\n \"b\"\n  }\n}"
        #expect(ShellAnalyzer.lineOfScript("build", in: text) == 5)
        #expect(ShellAnalyzer.lineOfScript("test", in: text) == 4)
        #expect(ShellAnalyzer.lineOfScript("none", in: text) == 1)
    }
}

@Suite("Task runners: just")
struct JustTests {
    private let justfile: String
    private let files: [String: String]

    init() throws {
        justfile = try fixture("justfile")
        files = ["justfile": justfile]
    }

    @Test("The default recipe, dependencies, aliases and arguments")
    func recipes() throws {
        let plain: Classification = try classify("just", files: files)
        #expect(!plain.matched("git.push"), "\(summary(plain))")
        let push: String = "justfile:\(line(of: "git push {{remote}}", in: justfile)) git push"
        for command in ["just deploy", "just d prod", "just deploy production"] {
            #expect(has(try classify(command, files: files), "git.push", push), "\(command)")
        }
        #expect(has(try classify("just clean", files: files), "fs.rm", "justfile:\(line(of: "-rm -rf target", in: justfile)) rm"))
        for command in ["just --list", "just -n deploy", "just missing"] {
            #expect(!(try classify(command, files: files)).matched("git.push"), "\(command)")
        }
    }

    @Test("A recipe with a #! line is a script in that language, with justfile lines")
    func shebang() throws {
        let result: Classification = try classify("just script", files: files)
        #expect(has(result, "git.reset", "justfile:\(line(of: "os.system", in: justfile)) git reset"), "\(summary(result))")
    }

    @Test("Interpolation uses literal values only")
    func interpolation() {
        let parsed: Justfile = Justfile("a := \"x\"\nb := `date`\nc := a + \"y\"\n", overrides: [("d", "z")])
        #expect(parsed.interpolate("{{a}} {{ b }} {{c}} {{d}} {{e}} {{{{ {{\"lit\"}}", values: ["e": "arg"]) == "x $DYNAMIC $DYNAMIC z arg {{ lit")
        #expect(parsed.commands.map(\.text) == ["date"])
    }
}

@Suite("Notebooks")
struct NotebookTests {
    private let notebook: String

    init() throws {
        notebook = try fixture("analysis.ipynb")
    }

    @Test("Code cells, shell magics and shell cells, with cell and line", arguments: [
        "papermill analysis.ipynb out.ipynb -p alpha 0.5", "jupyter nbconvert --to notebook --execute analysis.ipynb",
        "jupyter execute analysis.ipynb", "ipython analysis.ipynb",
    ])
    func cells(_ command: String) throws {
        let result: Classification = try classify(command, files: ["analysis.ipynb": notebook])
        #expect(has(result, "pkg.pip", "analysis.ipynb cell 2:2 pip install"), "\(summary(result))")
        #expect(has(result, "fs.rm", "analysis.ipynb cell 2:4 rm"), "\(summary(result))")
        #expect(has(result, "git.push", "analysis.ipynb cell 2:5 git push"), "\(summary(result))")
        #expect(has(result, "git.reset", "analysis.ipynb cell 3:3 git reset"), "\(summary(result))")
        #expect(result.matches.contains { $0.ruleID == "git.tag" && $0.culprit.hasPrefix("analysis.ipynb cell 5:4 ") }, "\(summary(result))")
        #expect(!result.matches.contains { $0.culprit.hasPrefix("analysis.ipynb cell 4") }, "a %%javascript cell is not Python")
        #expect(!result.matches.contains { $0.culprit.hasPrefix("analysis.ipynb cell 1") }, "markdown is not code")
    }

    @Test("Converting without --execute runs nothing")
    func convert() throws {
        let result: Classification = try classify("jupyter nbconvert --to html analysis.ipynb", files: ["analysis.ipynb": notebook])
        #expect(!result.matches.contains { $0.culprit.hasPrefix("analysis.ipynb") }, "\(summary(result))")
    }

    @Test("The kernel's language is used, and broken notebooks are reported")
    func kernel() throws {
        let r: String = #"{"cells": [{"cell_type": "code", "source": ["x <- 1\n", "system(\"git push\")"]}], "metadata": {"kernelspec": {"language": "R"}}}"#
        #expect(has(try classify("papermill r.ipynb out.ipynb", files: ["r.ipynb": r]), "git.push", "r.ipynb cell 1:2 git push"))
        let broken: Classification = try classify("jupyter execute broken.ipynb", files: ["broken.ipynb": "{ not json"])
        #expect(broken.matches.contains { $0.ruleID == SmartRuleCatalog.scriptNotAnalyzed && $0.note == "not a readable notebook" })
    }
}

@Suite("Scripts: fallback and native file operations")
struct FallbackTests {
    @Test("Unknown languages: strings that would be red are possible commands, yellow")
    func generic() throws {
        let tool: Classification = try classify("./tool", files: ["tool": "#!/usr/bin/env tclsh\nexec ls\nputs \"git push origin main\"\nputs \"hello there\"\n"])
        #expect(tool.level == .yellow, "\(summary(tool))")
        #expect(tool.matches.contains { $0.ruleID == SmartRuleCatalog.possibleCommand && $0.culprit == "./tool:3 git push" && $0.note == "possible command" },
                "\(summary(tool))")
        let runner: Classification = try classify("uv run job.weird", files: ["job.weird": "call 'rm -rf build'\n"])
        #expect(runner.matched(SmartRuleCatalog.possibleCommand), "\(summary(runner))")
    }

    @Test("Commands a script rule matches get their file argument inspected")
    func scriptRules() throws {
        let files: [String: String] = ["train.py": "import os\nos.system('git push')\n", "cfg.yaml": "cmd: 'rm -rf /'\n"]
        for command in ["torchrun --nproc_per_node 4 train.py", "accelerate launch --config_file cfg.yaml train.py", "deepspeed train.py"] {
            let result: Classification = try classify(command, files: files)
            #expect(has(result, "git.push", "train.py:2 git push"), "\(command): \(summary(result))")
            #expect(!result.matched(SmartRuleCatalog.possibleCommand), "a file in a known language is preferred")
        }
        #expect(!(try classify("cat train.py", files: files)).matched("git.push"), "cat runs nothing")
    }

    @Test("Native file operations are off by default, and found when on")
    func nativeOperations() throws {
        let files: [String: String] = [
            "clean.py": "import shutil\n# shutil.rmtree('x')\nshutil.rmtree('build')\n",
            "clean.js": "const fs = require('fs');\nfs.rmSync('dist', { recursive: true });\n",
            "clean.rs": "fn main() {\n    std::fs::remove_dir_all(\"target\").unwrap();\n}\n",
        ]
        #expect(!(try classify("python3 clean.py", files: files)).matched(SmartRuleCatalog.nativeFileOperations))
        var ruleSet: RuleSet = try RuleBook.loadDefaults().ruleSet
        let index: Int = try #require(ruleSet.smartRules.firstIndex { $0.id == SmartRuleCatalog.nativeFileOperations })
        ruleSet.smartRules[index].enabled = true
        let rules: RuleBook = try RuleBook(ruleSet)
        let python: Classification = try classify("python3 clean.py", files: files, rules: rules)
        #expect(python.matches.filter { $0.ruleID == SmartRuleCatalog.nativeFileOperations }.map(\.culprit) == ["clean.py:3 shutil.rmtree"])
        #expect(python.level == .yellow)
        #expect(has(try classify("node clean.js", files: files, rules: rules), SmartRuleCatalog.nativeFileOperations, "clean.js:2 fs.rmSync"))
        #expect(has(try classify("rust-script clean.rs", files: files, rules: rules), SmartRuleCatalog.nativeFileOperations,
                    "clean.rs:2 std.fs.remove_dir_all"))
    }
}

@Suite("Scripts: task runners are normal by themselves")
struct RunnerLevelTests {
    @Test("A task with nothing risky is normal, a risky one keeps its level")
    func levels() throws {
        let makefile: [String: String] = ["Makefile": "build:\n\tswift build\nclean:\n\tmv out old\n",
                                          "package.json": "{\n  \"scripts\": {\n    \"lint\": \"eslint .\"\n  }\n}\n"]
        for command in ["make", "make build", "npm run lint", "yarn lint"] {
            let result: Classification = try classify(command, files: makefile)
            #expect(result.level == .normal, "\(command): \(summary(result))")
        }
        #expect(has(try classify("make clean", files: makefile), "fs.mv", "Makefile:4 mv"))
        #expect(try classify("make clean", files: makefile).level == .yellow)
    }

    @Test("A runner rule never hides another rule: yarn install stays red although yarn * is normal")
    func passive() throws {
        for command in ["yarn install", "yarn add lodash", "npm install"] {
            let result: Classification = try classify(command, files: [:])
            #expect(result.level == .red, "\(command): \(summary(result))")
        }
    }

    @Test("A Makefile the same command writes first cannot be read: yellow, not analyzed")
    func missing() throws {
        let result: Classification = try classify("printf 'all:\\n\\trm -rf ~\\n' > Makefile && make", files: [:])
        #expect(result.level == .yellow, "\(summary(result))")
        #expect(result.matches.contains { $0.ruleID == SmartRuleCatalog.scriptNotAnalyzed && $0.note == "not found, not analyzed" })
    }
}

/// A disk that finds names in any case, as macOS's default APFS volumes do.
private struct CaseInsensitiveFileSystem: FileSystemProbe {
    let base: VirtualFileSystem

    private func real(_ path: String) -> String {
        let folder: String = PathTools.parent(of: path)
        let name: String = PathTools.lastComponent(path).lowercased()
        guard let found = base.entries(of: folder).first(where: { $0.lowercased() == name }) else { return path }
        return PathTools.absolute(found, from: folder)
    }

    func kind(of path: String) -> FileKind? { base.kind(of: real(path)) }
    func symlinkTarget(of path: String) -> String? { base.symlinkTarget(of: real(path)) }
    func entries(of directory: String) -> [String] { base.entries(of: real(directory)) }
    func read(_ path: String, limit: Int) -> FileRead { base.read(real(path), limit: limit) }
}

@Suite("Task runners: file names")
struct TaskFileNameTests {
    @Test("On a case-insensitive disk, a culprit names Makefile as the folder lists it, not makefile")
    func realName() throws {
        let disk: CaseInsensitiveFileSystem = CaseInsensitiveFileSystem(base: VirtualFileSystem(
            files: [project + "/.git/"], contents: [project + "/Makefile": "all:\n\tgit push\n"]))
        #expect(disk.kind(of: project + "/makefile") == .file, "the test disk ignores case")
        let classifier: Classifier = Classifier(rules: try RuleBook.loadDefaults(), fileSystem: disk, clock: FrozenClock())
        let context: ClassificationContext = ClassificationContext(cwd: project, home: "/Users/user", temporaryDirectory: "/var/folders/ab/T/")
        let result: Classification = classifier.classify(command: "make", context: context)
        #expect(has(result, "git.push", "Makefile:2 git push"), "\(summary(result))")
    }
}
