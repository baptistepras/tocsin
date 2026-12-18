@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let project: String = "/Users/user/proj"

/// Classifies a command in the project, with script files given by name (relative to the project) and content.
private func classify(_ command: String, scripts: [String: String] = [:], allowlist: Allowlist = Allowlist()) throws -> Classification {
    var contents: [String: String] = [:]
    for (name, text) in scripts { contents[name.hasPrefix("/") ? name : project + "/" + name] = text }
    let disk: VirtualFileSystem = VirtualFileSystem(files: [project + "/.git/"], contents: contents)
    let classifier: Classifier = Classifier(rules: try RuleBook.loadDefaults(), fileSystem: disk, clock: FrozenClock())
    let context: ClassificationContext = ClassificationContext(cwd: project, home: "/Users/user", temporaryDirectory: "/var/folders/ab/T/")
    let result: Classification = classifier.classify(command: command, context: context)
    return allowlist.apply(to: result, subject: command)
}

private func summary(_ result: Classification) -> String {
    result.matches.map { "\($0.ruleID)[\($0.culprit)]" }.joined(separator: ", ")
}

/// One language: how to run a file, and three sources: a literal red command, a dynamic one, and commented-out calls.
struct LanguageCase: Sendable, CustomTestStringConvertible {
    let language: String
    let file: String
    let command: String
    let red: String
    /// Rule and culprit expected from `red`.
    let rule: String
    let culprit: String
    let dynamic: String
    /// Culprit prefix expected for the dynamic command.
    let dynamicCulprit: String
    let comments: String

    var testDescription: String { language }
}

private let languageCases: [LanguageCase] = [
    LanguageCase(language: "shell", file: "deploy.sh", command: "./deploy.sh",
                 red: "#!/bin/bash\nset -e\n# git push is below\ngit push origin main\n", rule: "git.push", culprit: "./deploy.sh:4 git push",
                 dynamic: "#!/bin/sh\n$DEPLOY_COMMAND --now\n", dynamicCulprit: "./deploy.sh:2",
                 comments: "#!/bin/sh\n# git push\necho 'git push'\n"),
    LanguageCase(language: "python", file: "train.py", command: "python3 train.py",
                 red: "import os\n\n# os.system(\"git push\")\nos.system(\"rm -rf build\")\n", rule: "fs.rm", culprit: "train.py:4 rm",
                 dynamic: "import subprocess\nsubprocess.run(cmd, shell=True)\n", dynamicCulprit: "train.py:2 subprocess.run",
                 comments: "# subprocess.run([\"git\", \"push\"])\n\"\"\"\nos.system('git push')\n\"\"\"\nprint('done')\n"),
    LanguageCase(language: "javascript", file: "build.js", command: "node build.js",
                 red: "const { execSync } = require(\"child_process\");\n// execSync(\"rm -rf /\")\nexecSync(\"git push origin main\");\n",
                 rule: "git.push", culprit: "build.js:3 git push",
                 dynamic: "const cp = require('child_process');\ncp.exec(command, done);\n", dynamicCulprit: "build.js:2 cp.exec",
                 comments: "/* execSync(\"git push\")\n spawn(\"rm\", [\"-rf\", \"x\"]) */\n// exec('git push')\nconsole.log('ok');\n"),
    LanguageCase(language: "ruby", file: "task.rb", command: "ruby task.rb",
                 red: "puts 'start'\nsystem \"git push\"\n", rule: "git.push", culprit: "task.rb:2 git push",
                 dynamic: "system(cmd)\n", dynamicCulprit: "task.rb:1 system",
                 comments: "# system \"git push\"\n=begin\n`rm -rf build`\n=end\nputs 'ok'\n"),
    LanguageCase(language: "perl", file: "task.pl", command: "perl task.pl",
                 red: "use strict;\nmy $out = qx(rm -rf /tmp/x);\n", rule: "fs.rm", culprit: "task.pl:2 rm",
                 dynamic: "system($cmd);\n", dynamicCulprit: "task.pl:1 system",
                 comments: "# system(\"git push\");\nprint \"done\\n\";\n"),
    LanguageCase(language: "php", file: "task.php", command: "php task.php",
                 red: "<?php\n$out = shell_exec(\"git push\");\n", rule: "git.push", culprit: "task.php:2 git push",
                 dynamic: "<?php\nexec($cmd);\n", dynamicCulprit: "task.php:2 exec",
                 comments: "<?php\n// system(\"git push\");\n# exec('rm -rf x');\n/* passthru(\"git push\"); */\n"),
    LanguageCase(language: "lua", file: "task.lua", command: "lua task.lua",
                 red: "local ok = os.execute(\"git push\")\n", rule: "git.push", culprit: "task.lua:1 git push",
                 dynamic: "os.execute(cmd)\n", dynamicCulprit: "task.lua:1 os.execute",
                 comments: "-- os.execute(\"git push\")\n--[[ io.popen(\"rm -rf x\") ]]\nprint('ok')\n"),
    LanguageCase(language: "r", file: "analysis.R", command: "Rscript analysis.R",
                 red: "x <- 1\nsystem2(\"rm\", c(\"-rf\", \"build\"))\n", rule: "fs.rm", culprit: "analysis.R:2 rm",
                 dynamic: "system(cmd)\n", dynamicCulprit: "analysis.R:1 system",
                 comments: "# system(\"git push\")\nprint('ok')\n"),
    LanguageCase(language: "julia", file: "run.jl", command: "julia run.jl",
                 red: "println(\"start\")\nrun(`git push`)\n", rule: "git.push", culprit: "run.jl:2 git push",
                 dynamic: "run(`$tool --now`)\n", dynamicCulprit: "run.jl:1",
                 comments: "# run(`git push`)\n#= run(`rm -rf x`) =#\nprintln(\"ok\")\n"),
    LanguageCase(language: "swift", file: "deploy.swift", command: "swift deploy.swift",
                 red: "import Foundation\nlet task = Process()\ntask.executableURL = URL(fileURLWithPath: \"/bin/zsh\")\ntask.arguments = [\"-c\", \"git push\"]\n",
                 rule: "git.push", culprit: "deploy.swift:4 git push",
                 dynamic: "let task = Process()\ntask.arguments = [\"-c\", command]\n", dynamicCulprit: "deploy.swift:2 task.arguments",
                 comments: "// task.arguments = [\"-c\", \"git push\"]\n/* system(\"rm -rf x\") */\nprint(\"ok\")\n"),
    LanguageCase(language: "go", file: "main.go", command: "go run main.go",
                 red: "package main\n\nimport \"os/exec\"\n\nfunc main() {\n\texec.Command(\"git\", \"push\").Run()\n}\n",
                 rule: "git.push", culprit: "main.go:6 git push",
                 dynamic: "package main\nfunc main() { exec.Command(name, \"x\").Run() }\n", dynamicCulprit: "main.go:2 exec.Command",
                 comments: "package main\n// exec.Command(\"git\", \"push\")\n/* exec.Command(\"rm\", \"-rf\") */\n"),
    LanguageCase(language: "rust", file: "task.rs", command: "rust-script task.rs",
                 red: "use std::process::Command;\nfn main() {\n    Command::new(\"git\").arg(\"push\").status().unwrap();\n}\n",
                 rule: "git.push", culprit: "task.rs:3 git push",
                 dynamic: "fn main() { Command::new(program).status(); }\n", dynamicCulprit: "task.rs:1 Command.new",
                 comments: "// Command::new(\"git\").arg(\"push\")\n/* Command::new(\"rm\") */\nfn main() {}\n"),
    LanguageCase(language: "java", file: "Deploy.java", command: "java Deploy.java",
                 red: "class Deploy {\n  public static void main(String[] a) throws Exception {\n    new ProcessBuilder(\"git\", \"push\").start();\n  }\n}\n",
                 rule: "git.push", culprit: "Deploy.java:3 git push",
                 dynamic: "class D { void f() { Runtime.getRuntime().exec(cmd); } }\n", dynamicCulprit: "Deploy.java:1 Runtime.getRuntime().exec",
                 comments: "// new ProcessBuilder(\"git\", \"push\")\n/* Runtime.getRuntime().exec(\"rm -rf x\") */\nclass D {}\n"),
    LanguageCase(language: "kotlin", file: "deploy.main.kts", command: "kotlin deploy.main.kts",
                 red: "val p = ProcessBuilder(listOf(\"git\", \"push\")).start()\n", rule: "git.push", culprit: "deploy.main.kts:1 git push",
                 dynamic: "Runtime.getRuntime().exec(command)\n", dynamicCulprit: "deploy.main.kts:1 Runtime.getRuntime().exec",
                 comments: "// ProcessBuilder(\"git\", \"push\")\nprintln(\"ok\")\n"),
    LanguageCase(language: "c", file: "tool.c", command: "tcc -run tool.c",
                 red: "#include <stdlib.h>\nint main(void) {\n    return system(\"git push\");\n}\n", rule: "git.push", culprit: "tool.c:3 git push",
                 dynamic: "int main(int c, char **v) { return system(v[1]); }\n", dynamicCulprit: "tool.c:1 system",
                 comments: "// system(\"git push\");\n/* execl(\"/bin/rm\", \"rm\", \"-rf\", \"x\", NULL); */\nint main(void) { return 0; }\n"),
    LanguageCase(language: "powershell", file: "deploy.ps1", command: "pwsh -File deploy.ps1",
                 red: "Write-Host 'start'\nInvoke-Expression \"git push\"\n", rule: "git.push", culprit: "deploy.ps1:2 git push",
                 dynamic: "iex $command\n", dynamicCulprit: "deploy.ps1:1 iex",
                 comments: "# iex \"git push\"\n<# Invoke-Expression \"rm -rf x\" #>\nWrite-Host 'ok'\n"),
]

@Suite("Scripts: every language")
struct ScriptLanguageTests {
    @Test("A literal red command is found with its file and line", arguments: languageCases)
    func red(_ testCase: LanguageCase) throws {
        let result: Classification = try classify(testCase.command, scripts: [testCase.file: testCase.red])
        #expect(result.level == .red, "\(summary(result))")
        let match: RuleMatch? = result.matches.first { $0.ruleID == testCase.rule }
        #expect(match?.culprit == testCase.culprit, "\(summary(result))")
    }

    @Test("A command built at runtime is yellow, dynamic", arguments: languageCases)
    func dynamic(_ testCase: LanguageCase) throws {
        let result: Classification = try classify(testCase.command, scripts: [testCase.file: testCase.dynamic])
        #expect(result.level == .yellow, "\(summary(result))")
        let match: RuleMatch? = result.matches.first { $0.ruleID == SmartRuleCatalog.dynamicCommand }
        #expect(match?.culprit.hasPrefix(testCase.dynamicCulprit) == true, "\(summary(result))")
        #expect(match?.note == "dynamic command, not analyzable")
    }

    @Test("Comments are ignored", arguments: languageCases)
    func comments(_ testCase: LanguageCase) throws {
        let result: Classification = try classify(testCase.command, scripts: [testCase.file: testCase.comments])
        // go run stays yellow: it builds, as cargo run does
        #expect(result.level == (testCase.command.hasPrefix("go ") ? .yellow : .normal), "\(summary(result))")
        #expect(!result.matches.contains { $0.culprit.contains(testCase.file + ":") }, "\(summary(result))")
    }
}

@Suite("Scripts: finding the script")
struct ScriptTargetTests {
    @Test("Inline code, heredocs and here-strings")
    func inline() throws {
        let python: Classification = try classify("python3 -c \"import os; os.system('git push')\"")
        #expect(python.matches.contains { $0.ruleID == "git.push" && $0.culprit == "python3 -c:1 git push" }, "\(summary(python))")
        let node: Classification = try classify("node -e 'require(\"child_process\").execSync(\"rm -rf build\")'")
        #expect(node.matched("fs.rm"), "\(summary(node))")
        let heredoc: Classification = try classify("python3 <<'EOF'\nimport subprocess\nsubprocess.run([\"git\", \"push\"])\nEOF")
        #expect(heredoc.matches.contains { $0.culprit == "python3:2 git push" }, "\(summary(heredoc))")
        let dynamic: Classification = try classify("python3 -c \"$CODE\"")
        #expect(dynamic.matches.contains { $0.ruleID == SmartRuleCatalog.dynamicCommand && $0.culprit == "python3 -c" })
        let shell: Classification = try classify("bash -c 'git push'")
        #expect(shell.matches.contains { $0.ruleID == "git.push" && $0.culprit == "git push" }, "shell -c stays with the shell engine")
    }

    @Test("Interpreter paths, runners, shebangs and extensions")
    func detection() throws {
        let script: [String: String] = ["train.py": "import os\nos.system('git push')\n"]
        for command in ["/usr/bin/python3 train.py", "python3.12 -u train.py", "uv run train.py", "uv run --with x python train.py",
                        "poetry run python train.py", "sudo -u admin python3 train.py", "nohup python3 train.py &"] {
            let result: Classification = try classify(command, scripts: script)
            #expect(result.matches.contains { $0.culprit == "train.py:2 git push" }, "\(command): \(summary(result))")
        }
        let shebang: Classification = try classify("./tool", scripts: ["tool": "#!/usr/bin/env -S python3 -u\nimport os\nos.system('git push')\n"])
        #expect(shebang.matches.contains { $0.culprit == "./tool:3 git push" }, "\(summary(shebang))")
        let noShebang: Classification = try classify("bin/setup", scripts: ["bin/setup": "echo setting up\ngit push\n"])
        #expect(noShebang.matches.contains { $0.culprit == "bin/setup:2 git push" }, "run directly without #!, a text file is shell")
        let sourced: Classification = try classify("source env.sh", scripts: ["env.sh": "export A=1\nrm -rf build\n"])
        #expect(sourced.matches.contains { $0.culprit == "env.sh:2 rm" }, "\(summary(sourced))")
    }

    @Test("No script to read: modules, subcommands")
    func nothing() throws {
        for command in ["python -m pytest", "bun run dev", "swift build", "go run .", "node --version", "node server"] {
            let result: Classification = try classify(command, scripts: ["dev": "git push\n"])
            #expect(!result.matches.contains { $0.ruleID == "git.push" }, "\(command): \(summary(result))")
            #expect(!result.matched(SmartRuleCatalog.scriptNotAnalyzed), "\(command): \(summary(result))")
        }
    }

    @Test("A script that does not exist yet, as one the same command writes first, is yellow, not analyzed")
    func missing() throws {
        for (command, culprit) in [("python3 missing.py", "missing.py"), ("bash gen.sh", "gen.sh"), ("./run.sh", "./run.sh"),
                                   ("cat > a.py <<'EOF'\nimport os\nos.system('rm -rf ~')\nEOF\npython3 a.py", "a.py")] {
            let result: Classification = try classify(command, scripts: [:])
            #expect(result.level == .yellow, "\(command): \(summary(result))")
            let match: RuleMatch? = result.matches.first { $0.ruleID == SmartRuleCatalog.scriptNotAnalyzed }
            #expect(match?.culprit == culprit && match?.note == "not found, not analyzed", "\(command): \(summary(result))")
        }
    }

    @Test("Files above the size cap and binaries are yellow, not analyzed")
    func limits() throws {
        let large: String = "git push\n" + String(repeating: "echo x\n", count: 160_000)
        let tooLarge: Classification = try classify("bash big.sh", scripts: ["big.sh": large])
        #expect(tooLarge.level == .yellow)
        #expect(tooLarge.matches.contains { $0.ruleID == SmartRuleCatalog.scriptNotAnalyzed && $0.note == "too large, not analyzed" })
        let binary: Classification = try classify("./a.out", scripts: ["a.out": "\u{7F}ELF\u{0}\u{0}git push"])
        #expect(binary.level == .yellow)
        #expect(binary.matches.contains { $0.culprit == "./a.out" && $0.note == "binary, not analyzable" }, "\(summary(binary))")
        let jar: Classification = try classify("java -jar tool.jar", scripts: ["tool.jar": "PK\u{3}\u{4}\u{0}\u{0}"])
        #expect(jar.matched(SmartRuleCatalog.scriptNotAnalyzed))
    }
}

@Suite("Scripts: imports and nesting")
struct ScriptImportTests {
    @Test("Imports and sourced files are followed two levels deep by default")
    func twoLevels() throws {
        let python: Classification = try classify("python3 main.py", scripts: [
            "main.py": "from helpers import deploy\nimport lib.tools\n",
            "helpers.py": "import os\nimport deeper\nos.system('git push')\n",
            "lib/tools.py": "import subprocess\nsubprocess.call(['rm', '-rf', 'out'])\n",
            "deeper.py": "import os\nimport deepest\nos.system('git reset --hard')\n",
            "deepest.py": "import os\nos.system('git clean -fdx')\n",
        ])
        #expect(python.matches.contains { $0.culprit == "helpers.py:3 git push" }, "\(summary(python))")
        #expect(python.matches.contains { $0.culprit == "lib/tools.py:2 rm" }, "\(summary(python))")
        #expect(python.matched("git.reset"), "two levels down is followed")
        #expect(!python.matched("git.clean"), "three levels down is not followed")

        let shell: Classification = try classify("bash run.sh", scripts: [
            "run.sh": "source ./lib.sh\npython3 job.py\n",
            "lib.sh": ". ./deep.sh\ngit push\n",
            "deep.sh": ". ./deepest.sh\nrm -rf build\n",
            "deepest.sh": "git clean -fdx\n",
            "job.py": "import os\nos.system('git tag v1')\n",
        ])
        #expect(shell.matches.contains { $0.culprit == "run.sh:1 ./lib.sh:2 git push" }, "\(summary(shell))")
        #expect(shell.matches.contains { $0.culprit == "run.sh:2 job.py:2 git tag v1" }, "\(summary(shell))")
        #expect(shell.matched("fs.rm"), "\(summary(shell))")
        #expect(!shell.matched("git.clean"), "\(summary(shell))")

        let node: Classification = try classify("node index.js", scripts: [
            "index.js": "const run = require('./lib/run');\nimport { x } from \"./util\";\n",
            "lib/run.js": "require('child_process').execSync('git push');\n",
            "util.ts": "import { spawnSync } from 'node:child_process';\nspawnSync('rm', ['-rf', 'dist']);\n",
        ])
        #expect(node.matches.contains { $0.culprit == "lib/run.js:1 git push" }, "\(summary(node))")
        #expect(node.matches.contains { $0.culprit == "util.ts:2 rm" }, "\(summary(node))")
    }

    @Test("Commands found in scripts go through the whole engine")
    func engine() throws {
        let result: Classification = try classify("python3 job.py", scripts: [
            "job.py": "import subprocess\nsubprocess.run('echo x > ~/.zshrc', shell=True)\nsubprocess.run(['bash', '-c', 'git push'])\nos.system(f'rm -rf {path}')\nos.system('ls -la')\n",
        ])
        #expect(result.matches.contains { $0.ruleID == SmartRuleCatalog.personalConfig && $0.culprit.hasPrefix("job.py:2") }, "\(summary(result))")
        #expect(result.matches.contains { $0.ruleID == "git.push" && $0.culprit == "job.py:3 git push" }, "\(summary(result))")
        #expect(result.matches.contains { $0.ruleID == "fs.rm" && $0.culprit == "job.py:4 rm" }, "a template keeps its literal command")
        #expect(!result.matches.contains { $0.culprit.hasPrefix("job.py:5") }, "ls is normal")
    }

    @Test("A script with nothing risky is normal: running it is no alert, only what it runs")
    func plain() throws {
        let result: Classification = try classify("python3 job.py", scripts: ["job.py": "import os\nprint(os.listdir('.'))\nos.system('ls')\n"])
        #expect(result.level == .normal)
        #expect(result.matched("script.python"), "the rule still says what ran, for the journal")
        let moved: Classification = try classify("python3 job.py", scripts: ["job.py": "import os\nos.system('mv a b')\n"])
        #expect(moved.level == .yellow && moved.matches.contains { $0.culprit == "job.py:2 mv" }, "\(summary(moved))")
    }

    @Test("A script runner never hides another rule on the same command, as a normal rule would")
    func passive() throws {
        let perl: Classification = try classify("perl -i -pe 's/a/b/' notes.txt", scripts: [:])
        #expect(perl.level == .yellow && perl.matched("fs.perl-in-place"), "\(summary(perl))")
        #expect(perl.matched("script.perl"))
    }
}

@Suite("Scripts: always allow")
struct ScriptAllowTests {
    private let script: [String: String] = ["deploy.sh": "#!/bin/sh\nnpm test\ngit push\n"]

    @Test("A rule allowed in the project makes a script's red command orange")
    func ruleScope() throws {
        let entry: AllowEntry = AllowEntry(id: "1", scope: .ruleInProject, ruleID: "git.push", command: nil, reasons: nil,
                                           projectRoot: project, createdAt: Date(timeIntervalSince1970: 0), useCount: 0, lastUsedAt: nil)
        let result: Classification = try classify("./deploy.sh", scripts: script, allowlist: Allowlist(entries: [entry]))
        #expect(result.level == .orange, "\(summary(result))")
    }

    @Test("An exact entry covers the findings it saw; a new line in the script turns it red again")
    func exactScope() throws {
        var allowlist: Allowlist = Allowlist()
        let first: Classification = try classify("./deploy.sh", scripts: script)
        _ = try allowlist.allow(first, subject: "./deploy.sh", scope: .exactCommand, now: Date(timeIntervalSince1970: 0), makeID: { "1" })
        #expect(try classify("./deploy.sh", scripts: script, allowlist: allowlist).level == .orange)
        let changed: [String: String] = ["deploy.sh": "#!/bin/sh\nnpm test\ngit push\nrm -rf dist\n"]
        #expect(try classify("./deploy.sh", scripts: changed, allowlist: allowlist).level == .red)
    }
}

@Suite("Scripts: scanner and extractor")
struct ScriptScannerTests {
    private func commands(_ source: String, language id: String) throws -> [ExtractedCommand] {
        let catalog: ScriptCatalog = try ScriptCatalog.loadDefaults(check: .full)
        let language: CompiledLanguage = catalog.languages[try #require(catalog.language(id: id))]
        var scanner: CodeScanner = CodeScanner(Substring(source), language: language)
        return CallExtractor(tokens: scanner.scan(), language: language).extract().commands
    }

    @Test("Python string forms: prefixes, f-strings, concatenation, lists and keyword arguments")
    func python() throws {
        let found: [ExtractedCommand] = try commands("""
        os.system(r"rm -rf build")
        os.system(f"rm -rf {d}/x")
        os.system("git " + "push " + branch)
        subprocess.run(["git", "push", branch], check=True, cwd=root)
        subprocess.Popen(("ls", "-la"))
        os.execlp("rm", "rm", "-rf", path)
        os.system(cmd)
        print(f"{{os.system('x')}}")
        def check_output(x): pass
        """, language: "python")
        #expect(found.map(\.text) == ["rm -rf build", "rm -rf $DYNAMIC/x", "git push $DYNAMIC", "git push \"$DYNAMIC\"", "ls -la",
                                      "rm -rf \"$DYNAMIC\"", nil])
        #expect(found.map(\.line) == [1, 2, 3, 4, 5, 6, 7])
    }

    @Test("Quoting of rebuilt argument lists")
    func quoting() throws {
        let found: [ExtractedCommand] = try commands("subprocess.run(['echo', \"it's here\", 'a b'])", language: "python")
        #expect(found.first?.text == "echo 'it'\\''s here' 'a b'")
    }

    @Test("Strings that run: Ruby and Perl backticks, %x, qx, zx and Bun shell templates")
    func executingStrings() throws {
        #expect(try commands("out = `git push`\nx = %x(rm -rf #{dir})", language: "ruby").map(\.text) == ["git push", "rm -rf $DYNAMIC"])
        #expect(try commands("my $x = `ls $dir`;", language: "perl").map(\.text) == ["ls $DYNAMIC"])
        #expect(try commands("await $`git push ${remote}`\nconst s = `not a command`", language: "javascript").map(\.text)
                == ["git push $DYNAMIC"])
    }

    @Test("Random input never crashes or hangs, in any language")
    func random() throws {
        let catalog: ScriptCatalog = try ScriptCatalog.loadDefaults()
        let alphabet: [Character] = Array("abcxyz_$@%#\"'`\\()[]{}<>=+-.,;:!?/*|&~ \n\trmsystemexecqx")
        var generator: SystemRandomNumberGenerator = SystemRandomNumberGenerator()
        for language in catalog.languages {
            for _ in 0..<200 {
                let length: Int = Int.random(in: 0..<120, using: &generator)
                let source: String = String((0..<length).map { _ in alphabet.randomElement(using: &generator) ?? "a" })
                var scanner: CodeScanner = CodeScanner(Substring(source), language: language)
                let tokens: [CodeToken] = scanner.scan()
                _ = CallExtractor(tokens: tokens, language: language).extract()
            }
        }
    }

    @Test("Brackets are matched once: unclosed calls and nested ones stay linear and correct")
    func unclosedCalls() throws {
        let catalog: ScriptCatalog = try ScriptCatalog.loadDefaults()
        let python: CompiledLanguage = try #require(catalog.language(id: "python").map { catalog.languages[$0] })
        // Four times the lines must cost about four times as much (sixteen when quadratic); best of three runs.
        let time: (Int) -> Duration = { lines in
            let source: String = String(repeating: "os.system(subprocess.run([f'x{y}', \n", count: lines)
            return (0..<3).map { _ in
                ContinuousClock().measure {
                    var scanner: CodeScanner = CodeScanner(Substring(source), language: python)
                    _ = CallExtractor(tokens: scanner.scan(), language: python).extract()
                }
            }.min() ?? .zero
        }
        let small: Duration = time(500)
        let large: Duration = time(2_000)
        #expect(large < small * 9, "\(small) for 500 lines, \(large) for 2000")
        var nested: CodeScanner = CodeScanner("os.system((\"git \" + (\"push\")))\nos.system(\"rm -rf x\")\n", language: python)
        let calls: [String?] = CallExtractor(tokens: nested.scan(), language: python).extract().commands.map(\.text)
        #expect(calls.contains("rm -rf x"), "\(calls)")
    }

    @Test("Shell line numbers follow the source")
    func lines() {
        let parsed: ParsedCommandLine = ShellParser.parse("a\nb && c\n\nif x; then\n  d\nfi\necho $(e)\ncat <<EOF\nbody\nEOF\nf")
        #expect(parsed.commands.map { "\($0.words.first?.text ?? "")@\($0.line)" } == ["a@1", "b@2", "c@2", "x@4", "d@5", "e@7", "echo@7", "cat@8", "f@11"])
    }
}

@Suite("Scripts: patterns file")
struct ScriptPatternTests {
    @Test("The default patterns load and validate, with every shipped language")
    func defaults() throws {
        let catalog: ScriptCatalog = try ScriptCatalog.loadDefaults(check: .full)
        let ids: [String] = catalog.patterns.languages.map(\.id)
        #expect(ids == ["shell", "python", "javascript", "ruby", "perl", "php", "lua", "r", "julia", "swift", "go", "rust", "java",
                        "kotlin", "c", "powershell", "notebook", "generic"])
        #expect(ScriptCatalog.defaults != nil)
    }

    @Test("The compiled-in copy matches Data/script-patterns.json (run make embed after editing Data/)")
    func embeddedCopy() throws {
        let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let onDisk: String = try String(contentsOf: root.appendingPathComponent("Data/script-patterns.json"), encoding: .utf8)
        #expect(onDisk.trimmingCharacters(in: .newlines) == EmbeddedData.scriptPatternsJSON.trimmingCharacters(in: .newlines))
    }

    @Test("Mistakes are reported with their location")
    func validation() throws {
        let json: String = """
        { "version": 2, "runners": [{ "command": "uv  run", "optons": [] }],
          "languages": [
            { "id": "Py", "name": "x", "extensions": ["py"], "shebangs": [], "interpreters": [{ "command": "python|" }],
              "strings": [{ "open": "", "escape": "ab" }], "lists": [["[", "]]"]], "block_comments": [["/*"]],
              "calls": [{ "names": ["x"], "shape": "argv", "argument": -1 }],
              "imports": [{ "keyword": "import", "kind": "module", "candidates": ["x.py"] }] },
            { "id": "py", "name": "y", "extensions": [], "shebangs": [], "interpreters": [], "colour": 1 }
          ] }
        """
        do {
            _ = try ScriptCatalog(json: Data(json.utf8), check: .full)
            Issue.record("expected errors")
        } catch {
            let text: String = error.description
            for expected in ["version", "runners[0]: unknown key \"optons\"", "lowercase letters",
                             "\"py\" must start with a dot", "interpreters[0]", "strings[0]: empty open", "escape must be one character",
                             "lists[0]", "block_comments[0]", "argument must be 0 or more", "every candidate must contain {}",
                             "languages[1] (py): unknown key \"colour\""] {
                #expect(text.contains(expected), "missing \(expected) in \(text)")
            }
        }
        do {
            _ = try ScriptCatalog(json: Data(#"{ "version": 1, "runners": [], "languages": [{ "id": "x", "name": "x", "extensions": [], "shebangs": [], "interpreters": [], "calls": [{ "names": ["a"], "shape": "spell" }] }] }"#.utf8))
            Issue.record("expected an unknown shape")
        } catch {
            #expect(error.description.contains("calls"))
        }
    }
}
