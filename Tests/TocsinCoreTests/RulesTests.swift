@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// The default rule book, loaded once per test.
private func defaults() throws -> RuleBook {
    try RuleBook.loadDefaults(check: .full)
}

/// Matches a command line's first command, with words taken from the shell parser, as the classifier does: the
/// script and runner rules never hide another rule.
private func matches(_ command: String, in book: RuleBook) throws -> [SimpleRuleMatch] {
    let words: [String] = ShellParser.parse(command).commands.first?.words.map(\.text) ?? []
    return book.matchSimpleRules(words, passive: try ScriptCatalog.loadDefaults().passiveRules)
}

/// The problems a rule set has, or an empty list when it is valid.
private func issues(_ ruleSet: RuleSet) -> [RuleIssue] {
    do {
        _ = try RuleBook(ruleSet)
        return []
    } catch {
        return error.issues
    }
}

/// The problems of a rules file given as JSON text.
private func issues(json: String) -> [RuleIssue] {
    do {
        _ = try RuleBook(json: Data(json.utf8))
        return []
    } catch {
        return error.issues
    }
}

/// Whether one of the issues mentions the text, in its location or message.
private func mentions(_ issues: [RuleIssue], _ text: String) -> Bool {
    issues.contains { $0.description.contains(text) }
}

@Suite("Rules: defaults")
struct DefaultRulesTests {
    @Test("The default rules load and validate")
    func load() throws {
        let book: RuleBook = try defaults()
        #expect(book.ruleSet.simpleRules.count > 150)
        let fast: RuleBook = try RuleBook.loadDefaults()
        #expect(fast.ruleSet == book.ruleSet)
        #expect(fast.simpleRules.count == book.ruleSet.simpleRules.count + LockedRules.simpleRules.count)
    }

    @Test("Built-in locked rules always apply, and a rules file cannot lock, warn or use the locked. prefix")
    func builtInLocked() throws {
        #expect(LockedRules.simpleRules.count > 10)
        #expect(LockedRules.simpleRules.allSatisfy { $0.locked == true && $0.level == .red && $0.warning != nil })
        #expect(LockedRules.warning(for: "locked.crontab-edit") == .persistence)
        #expect(LockedRules.warning(for: SmartRuleCatalog.toolProtection) == .toolProtection)
        var ruleSet: RuleSet = try defaults().ruleSet
        ruleSet.simpleRules = [SimpleRule(id: "proc.pkill", level: .normal, pattern: "pkill", description: "Stops processes")]
        let book: RuleBook = try RuleBook(ruleSet)
        let matches: [SimpleRuleMatch] = book.matchSimpleRules(["pkill", "Tocsin"])
        #expect(matches.map(\.rule.id).sorted() == ["locked.stop-tocsin", "proc.pkill"], "a normal rule does not hide a locked one")
        var locking: RuleSet = ruleSet
        locking.simpleRules.append(SimpleRule(id: "x.mine", level: .red, pattern: "foo", description: "Mine", locked: true))
        #expect(mentions(issues(locking), "only Tocsin's built-in rules can be locked"))
        var warning: RuleSet = ruleSet
        warning.simpleRules.append(SimpleRule(id: "x.mine", level: .red, pattern: "foo", description: "Mine", warning: .permanent))
        #expect(mentions(issues(warning), "only Tocsin's built-in rules can be locked"))
        var prefixed: RuleSet = ruleSet
        prefixed.simpleRules.append(SimpleRule(id: "locked.mine", level: .red, pattern: "foo", description: "Mine"))
        #expect(mentions(issues(prefixed), "reserved for Tocsin's built-in rules"))
    }

    @Test("The compiled-in copy matches Data/rules.json (run make embed after editing Data/)")
    func embeddedCopy() throws {
        let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let onDisk: String = try String(contentsOf: root.appendingPathComponent("Data/rules.json"), encoding: .utf8)
        let trimmedDisk: String = onDisk.trimmingCharacters(in: .newlines)
        let trimmedEmbedded: String = EmbeddedData.rulesJSON.trimmingCharacters(in: .newlines)
        #expect(trimmedDisk == trimmedEmbedded)
        let lockedOnDisk: String = try String(contentsOf: root.appendingPathComponent("Data/locked-rules.json"), encoding: .utf8)
        #expect(lockedOnDisk.trimmingCharacters(in: .newlines) == EmbeddedData.lockedRulesJSON.trimmingCharacters(in: .newlines))
    }

    @Test("Every smart rule the classifier knows is in the defaults, with its expected state")
    func smartRules() throws {
        let book: RuleBook = try defaults()
        let ids: [String] = book.ruleSet.smartRules.map(\.id)
        let missing: [String] = SmartRuleCatalog.definitions.map(\.id).filter { !ids.contains($0) }
        #expect(missing.isEmpty)
        let protection: SmartRule? = book.smartRule(SmartRuleCatalog.toolProtection)
        #expect(protection?.level == .red)
        #expect(protection?.locked == true)
        #expect(book.smartRule(SmartRuleCatalog.secretRead)?.level == .red)
        #expect(book.smartRule(SmartRuleCatalog.secretSearch)?.level == .yellow)
        #expect(book.smartRule(SmartRuleCatalog.localhost)?.level == .normal)
        #expect(book.smartRule(SmartRuleCatalog.nativeFileOperations)?.isEnabled == false)
        let launchers: Int = book.smartPatterns[SmartRuleCatalog.background]?["launchers"]?.count ?? 0
        #expect(launchers > 0)
    }

    @Test("Path lists parse into locations and names")
    func paths() throws {
        let book: RuleBook = try defaults()
        let memory: PathPattern? = book.safePaths.first { $0.source == "~/.claude/projects/*/memory" }
        #expect(memory?.anchor == .home)
        #expect(memory?.components.map(\.pattern) == [".claude", "projects", "*", "memory"])
        let temporary: PathPattern? = book.safePaths.first { $0.source == "$TMPDIR" }
        #expect(temporary?.anchor == .temporary)
        #expect(temporary?.components.isEmpty == true)
        let env: PathPattern? = book.secretPaths.first { $0.source == ".env" }
        #expect(env?.isName == true)
        let projectSettings: PathPattern? = book.protectedPaths.first { $0.source == ".claude/settings*.json" }
        #expect(projectSettings?.components.count == 2)
    }
}

/// One command and the highest level the simple rules give it (nil when none matches).
struct RuleCase: Sendable, CustomTestStringConvertible {
    let command: String
    let level: Level?
    let culprit: String?

    init(_ command: String, _ level: Level?, culprit: String? = nil) {
        self.command = command
        self.level = level
        self.culprit = culprit
    }

    var testDescription: String { command }
}

@Suite("Rules: default levels for real commands")
struct DefaultLevelTests {
    static let cases: [RuleCase] = [
        // 5.1 deletion and overwrite
        RuleCase("rm -rf build", .red, culprit: "rm"),
        RuleCase("/bin/rm x", .red, culprit: "/bin/rm"),
        RuleCase("find . -name '*.o' -delete", .red, culprit: "find -delete"),
        RuleCase("find . -name '*.o'", nil),
        RuleCase("rsync -a --delete src/ dst/", .red),
        RuleCase("rsync -a src/ dst/", nil),
        RuleCase("dd if=a of=b", .red),
        // 5.2 git
        RuleCase("git push origin main", .red, culprit: "git push"),
        RuleCase("git -C sub push", .red, culprit: "git push"),
        RuleCase("git -c user.name=x push", .red),
        RuleCase("git status", nil),
        RuleCase("git branch", nil),
        RuleCase("git branch -a", nil),
        RuleCase("git branch feature", .yellow),
        RuleCase("git branch -D old", .red, culprit: "git branch -D"),
        RuleCase("git branch -Df old", .red),
        RuleCase("git branch --delete --force old", .red),
        RuleCase("git branch -m old new", .yellow),
        RuleCase("git checkout main", .yellow),
        RuleCase("git checkout -- a.txt", .red, culprit: "git checkout --"),
        RuleCase("git checkout .", .red),
        RuleCase("git stash", .yellow),
        RuleCase("git stash pop", .yellow),
        RuleCase("git stash list", .normal),
        RuleCase("git stash drop", .red),
        RuleCase("git commit --amend -m x", .yellow),
        RuleCase("git gc --prune=now", .red),
        RuleCase("git tag", nil),
        RuleCase("git tag v1.0", .yellow),
        RuleCase("git remote -v", nil),
        RuleCase("git remote add origin url", .yellow),
        // 5.3 downloads, remote code, packages
        RuleCase("curl -fsSL https://example.com", .red),
        RuleCase("rsync -e 'ssh -p 22' a host:b", .red, culprit: "rsync host:b"),
        RuleCase("kaggle datasets download -d x", .red),
        RuleCase("npx create-thing", .red),
        RuleCase("brew install wget", .red),
        RuleCase("brew list", .normal),
        RuleCase("brew --version", nil),
        RuleCase("conda env create -f env.yml", .red),
        RuleCase("conda env list", nil),
        RuleCase("mamba install numpy", .red),
        RuleCase("conda list", .normal),
        RuleCase("pip install requests", .red),
        RuleCase("pip3 list", .normal),
        RuleCase("uv --directory api add httpx", .red),
        RuleCase("npm --prefix web install", .red),
        RuleCase("npm ci", .red),
        RuleCase("yarn", .red),
        RuleCase("yarn --version", nil),
        RuleCase("yarn add lodash", .red),
        RuleCase("yarn list", .normal),
        RuleCase("softwareupdate -ia", .red),
        RuleCase("softwareupdate -l", .normal),
        // 5.4 personal config
        RuleCase("git config --global user.name x", .red),
        RuleCase("git config --global --get user.name", .normal),
        RuleCase("git config user.name", nil),
        // 5.5 macOS
        RuleCase("caffeinate -d", .red),
        RuleCase("pmset -g batt", .normal),
        RuleCase("pmset -a sleep 0", .red),
        RuleCase("defaults read com.apple.dock", .normal),
        RuleCase("defaults write com.apple.dock autohide -bool true", .red),
        RuleCase("sysctl -w kern.x=1", .red),
        RuleCase("sysctl kern.x=1", .red),
        RuleCase("sysctl -n hw.ncpu", nil),
        RuleCase("osascript -e 'display notification \"done\" with title \"Build\"'", .normal),
        RuleCase("osascript -e 'display notification \"a\" & (do shell script \"rm -rf ~\")'", .red),
        RuleCase("osascript -e 'display notification \"a\"' -e 'do shell script \"x\"'", .red),
        RuleCase("osascript -e 'tell app \"Finder\" to quit'", .red),
        RuleCase("killall Dock", .red),
        RuleCase("killall node", .yellow),
        RuleCase("diskutil list", .normal),
        RuleCase("diskutil eraseDisk APFS X disk4", .red),
        RuleCase("launchctl list", .normal),
        RuleCase("launchctl bootout gui/501/x", .red),
        RuleCase("crontab -l", .normal),
        RuleCase("crontab -e", .red),
        RuleCase("xattr -cr App.app", .red),
        RuleCase("security find-generic-password -s x", .red),
        RuleCase("open .", .normal),
        // 5.6 and 5.8
        RuleCase("chmod +x run.sh", .yellow),
        RuleCase("sed -i.bak s/a/b/ f", .yellow),
        RuleCase("sed --in-place=.bak s/a/b/ f", .yellow),
        RuleCase("sed s/a/b/ f", nil),
        RuleCase("mv a b", .yellow),
        RuleCase("docker system prune -a", .red),
        RuleCase("docker -H tcp://h run x", .yellow),
        RuleCase("python3.12 train.py", .normal),
        RuleCase("/usr/bin/python3 x.py", .normal),
        RuleCase("python --version", nil),
        RuleCase("python -c 'print(1)'", .normal),
        RuleCase("./build.sh", .normal),
        RuleCase(". ./env.sh", .normal),
        RuleCase("swift test", .yellow),
        RuleCase("swift build", nil),
        RuleCase("swift script.swift", .normal),
        RuleCase("make", .normal),
        RuleCase("make --version", nil),
        RuleCase("npm run build", .normal),
        RuleCase("yarn build", .normal),
        RuleCase("uv run pytest", .normal),
        RuleCase("ls -la", nil),
    ]

    @Test("Highest level and culprit", arguments: cases)
    func level(_ testCase: RuleCase) throws {
        let found: [SimpleRuleMatch] = try matches(testCase.command, in: try defaults())
        let highest: Level? = found.map(\.rule.level).max()
        #expect(highest == testCase.level)
        if let culprit = testCase.culprit {
            let top: SimpleRuleMatch? = found.max { $0.rule.level < $1.rule.level }
            #expect(top?.culprit == culprit)
        }
    }

    @Test("Word indices point at the matched words")
    func indices() throws {
        let found: [SimpleRuleMatch] = try defaults().matchSimpleRules(["git", "-C", "x", "branch", "-D", "old"])
        let red: SimpleRuleMatch? = found.first { $0.rule.id == "git.branch-force-delete" }
        #expect(red?.wordIndices == [0, 3, 4])
    }
}

@Suite("Rules: patterns")
struct PatternTests {
    @Test("Globs")
    func globs() {
        #expect(Glob("*").matches(""))
        #expect(Glob("python3.*").matches("python3.12"))
        #expect(!Glob("python3.*").matches("python3"))
        #expect(Glob("-i*").matches("-i.bak"))
        #expect(Glob("a?c").matches("abc"))
        #expect(!Glob("a?c").matches("ac"))
        #expect(Glob("*:*").matches("host:/path"))
        #expect(Glob("*a*b*").matches("xxaxxbxx"))
        #expect(!Glob("*a*b").matches("xxbxxa"))
        #expect(Glob("ls").isLiteral)
    }

    @Test("Globs match non-ASCII text by character")
    func unicodeGlobs() {
        #expect(Glob("caf?").matches("café"))
        #expect(Glob("*é*").matches("résumé.txt"))
        #expect(Glob("données*").matches("données-2026.csv"))
        #expect(!Glob("a?").matches("aéé"))
    }

    @Test("Commands are tested only against entries that can match their name, in order")
    func nameIndex() {
        let index: NameIndex = NameIndex([[Glob("npm")], [Glob("python3.*")], [Glob("yarn"), Glob("npm")], [Glob("*")]])
        #expect(index.candidates("npm") == [0, 1, 2, 3])
        #expect(index.candidates("yarn") == [1, 2, 3])
        #expect(index.candidates("ls") == [1, 3])
        #expect(NameIndex([[Glob("make")]]).candidates("just").isEmpty)
    }

    @Test("Regular expressions match the whole argument")
    func regex() throws {
        let matcher: ArgumentMatcher = try ArgumentMatcher.parse("re:ab+")
        #expect(matcher.matches("abb"))
        #expect(!matcher.matches("xabb"))
        #expect(!matcher.matches("abbx"))
    }

    @Test("Malformed patterns are refused")
    func malformed() {
        for source in ["", "   ", "git |push", "git push|", "-rf", "git -D|branch"] {
            #expect(throws: RuleFormatError.self) { try CommandPattern(source) }
        }
    }

    @Test("Options are found anywhere; positionals in order; -- ends options")
    func positions() throws {
        let pattern: CommandPattern = try CommandPattern("git checkout --")
        let anywhere: [Int]? = pattern.match(CommandArguments(["checkout", "main", "--", "f"], optionsWithValue: []))
        #expect(anywhere == [0, 2])
        let afterEnd: CommandArguments = CommandArguments(["checkout", "--", "-D"], optionsWithValue: [])
        #expect(afterEnd.positionals.map(\.word) == ["checkout", "-D"])
        let stdin: CommandArguments = CommandArguments(["-"], optionsWithValue: [])
        #expect(stdin.positionals.count == 1)
        let grouped: CommandArguments = CommandArguments(["-xzf", "a.tgz", "dir"], optionsWithValue: ["-f"])
        #expect(grouped.positionals.map(\.word) == ["dir"])
    }

    @Test("Single-letter options match inside clusters, not inside long options or values")
    func clusters() throws {
        let alternatives: [Glob] = [Glob("-D")]
        #expect(CommandPattern.option("-fD", matchesAny: alternatives))
        #expect(!CommandPattern.option("--Delete", matchesAny: alternatives))
        #expect(!CommandPattern.option("-D.bak", matchesAny: [Glob("-x")]))
    }

    @Test("Command names: a slash in the pattern matches the whole word")
    func names() throws {
        let local: CommandPattern = try CommandPattern("./*")
        #expect(local.matchesName("./run.sh"))
        #expect(!local.matchesName("run.sh"))
        let plain: CommandPattern = try CommandPattern("rm")
        #expect(plain.matchesName("/bin/rm"))
        #expect(!plain.matchesName("rmdir"))
    }

    @Test("Path entries")
    func pathEntries() throws {
        #expect(try PathPattern("/").components.isEmpty)
        #expect(try PathPattern("~").anchor == .home)
        #expect(try PathPattern("$HOME/.ssh/").components.map(\.pattern) == [".ssh"])
        for bad in ["", "~/a/../b", "/a//b", "$FOO/x", "**/x", "./x"] {
            #expect(throws: RuleFormatError.self) { try PathPattern(bad) }
        }
    }
}

@Suite("Rules: validation")
struct ValidationTests {
    /// The defaults as an editable value.
    private func base() throws -> RuleSet {
        try defaults().ruleSet
    }

    /// The index of a smart rule in the defaults.
    private func smartIndex(_ ruleSet: RuleSet, _ id: String) throws -> Int {
        try #require(ruleSet.smartRules.firstIndex { $0.id == id })
    }

    @Test("Duplicate ids are refused")
    func duplicates() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules.append(ruleSet.simpleRules[0])
        #expect(mentions(issues(ruleSet), "duplicate id \"fs.rm\""))
    }

    @Test("Ids must look like group.name")
    func ids() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules[0].id = "Rm"
        ruleSet.simpleRules[1].id = "smart.mine"
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "invalid id \"Rm\""))
        #expect(mentions(found, "smart. prefix is reserved"))
    }

    @Test("Orange is not a rule level")
    func orange() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules[0].level = .orange
        #expect(mentions(issues(ruleSet), "orange is not a rule level"))
    }

    @Test("Tool protection stays red, on, locked and present")
    func lockedRule() throws {
        var ruleSet: RuleSet = try base()
        let index: Int = try smartIndex(ruleSet, SmartRuleCatalog.toolProtection)
        ruleSet.smartRules[index].level = .yellow
        ruleSet.smartRules[index].enabled = false
        ruleSet.smartRules[index].locked = false
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "must stay red"))
        #expect(mentions(found, "cannot be disabled"))
        #expect(mentions(found, "cannot be unlocked"))
        ruleSet.smartRules.remove(at: index)
        #expect(mentions(issues(ruleSet), "smart.tool-protection is required"))
    }

    @Test("A rule the file locks must be red too")
    func userLocked() throws {
        var ruleSet: RuleSet = try base()
        let index: Int = try smartIndex(ruleSet, SmartRuleCatalog.background)
        ruleSet.smartRules[index].locked = true
        #expect(mentions(issues(ruleSet), "must stay red"))
    }

    @Test("Unknown smart rules and parameters are refused")
    func unknownSmart() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.smartRules.append(SmartRule(id: "smart.magic", level: .red, description: "x"))
        let index: Int = try smartIndex(ruleSet, SmartRuleCatalog.localhost)
        ruleSet.smartRules[index].parameters?["ports"] = ["80"]
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "smart.magic"))
        #expect(mentions(found, "parameters.ports: unknown parameter"))
    }

    @Test("Bad patterns, conditions and paths are located precisely")
    func badValues() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules[0].pattern = "rm |"
        ruleSet.simpleRules[1].anyArgument = ["re:(unclosed"]
        ruleSet.simpleRules[2].everyArgument = []
        ruleSet.simpleRules[3].anyArgument = ["Dock|Finder"]
        ruleSet.safePaths.append("~/a/../b")
        ruleSet.secretPaths.append("$FOO/x")
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "simple_rules[0] (fs.rm).pattern"))
        #expect(mentions(found, "simple_rules[1] (fs.rmdir).any_argument[0]: invalid regular expression"))
        #expect(mentions(found, "simple_rules[2] (fs.unlink).every_argument: must not be empty"))
        #expect(mentions(found, "cannot use . or .."))
        #expect(mentions(found, "unknown variable $FOO"))
        #expect(mentions(found, "simple_rules[3] (fs.shred).any_argument[0]: | does not separate"))
        #expect(found.count == 6)
    }

    @Test("Version and command syntax are checked")
    func topLevel() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.version = 2
        ruleSet.commands["git"]?.optionsWithValue = ["C"]
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "unsupported version 2"))
        #expect(mentions(found, "commands.git.options_with_value[0]"))
    }

    @Test("Command syntax fields are checked")
    func commandFields() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.commands["cp"]?.writes = ["destination"]
        ruleSet.commands["sudo"]?.prefix?.marks = ["root"]
        ruleSet.commands["find"]?.search?.roots = "everywhere"
        ruleSet.commands["tee"]?.overwriteUnless = ["a"]
        let found: [RuleIssue] = issues(ruleSet)
        #expect(mentions(found, "commands.cp.writes[0]: unknown argument spec"))
        #expect(mentions(found, "commands.sudo.prefix.marks: unknown mark"))
        #expect(mentions(found, "commands.find.search.roots: unknown value"))
        #expect(mentions(found, "commands.tee.overwrite_unless[0]"))
        let typo: String = EmbeddedData.rulesJSON.replacingOccurrences(of: #""prefix": { "marks": ["sudo"] } },"#,
                                                                       with: #""prefix": { "mark": ["sudo"] } },"#)
        #expect(mentions(issues(json: typo), "commands.sudo.prefix: unknown key \"mark\""))
    }

    @Test("Typos in keys are reported, with the rule id")
    func unknownKeys() {
        let json: String = EmbeddedData.rulesJSON.replacingOccurrences(
            of: #""id": "git.push", "level": "red","#, with: #""id": "git.push", "levl": "red", "level": "red","#)
        #expect(mentions(issues(json: json), "simple_rules[17] (git.push): unknown key \"levl\""))
    }

    @Test("Unknown levels and invalid JSON are reported")
    func decoding() {
        let purple: String = EmbeddedData.rulesJSON.replacingOccurrences(
            of: #""id": "fs.rm", "level": "red""#, with: #""id": "fs.rm", "level": "purple""#)
        #expect(mentions(issues(json: purple), "simple_rules[0].level: unknown level"))
        #expect(mentions(issues(json: "{ not json"), "not valid JSON"))
        #expect(mentions(issues(json: "[]"), "top level must be an object"))
        #expect(mentions(issues(json: #"{"version": 1}"#), "missing key"))
    }

    @Test("Normal rules win over other rules matching the same command")
    func normalWins() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules = [
            SimpleRule(id: "t.red", level: .red, pattern: "tool", description: "x"),
            SimpleRule(id: "t.read", level: .normal, pattern: "tool show", description: "x"),
        ]
        let book: RuleBook = try RuleBook(ruleSet)
        #expect(book.matchSimpleRules(["tool", "show"]).map(\.rule.id) == ["t.read"])
        #expect(book.matchSimpleRules(["tool", "set"]).map(\.rule.id) == ["t.red"])
    }

    @Test("Fast mode skips hand-editing checks; a bad regular expression then matches nothing")
    func fastMode() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules = [SimpleRule(id: "t.bad", level: .red, pattern: "tool", description: "x", anyArgument: ["re:(bad"])]
        let book: RuleBook = try RuleBook(ruleSet, check: .fast)
        #expect(book.matchSimpleRules(["tool", "(bad"]).isEmpty)
        let extraKey: String = EmbeddedData.rulesJSON.replacingOccurrences(of: #""version": 1,"#, with: #""version": 1, "extra": true,"#)
        let loaded: RuleBook? = try? RuleBook(json: Data(extraKey.utf8), check: .fast)
        #expect(loaded != nil)
        #expect(mentions(issues(json: extraKey), "file: unknown key \"extra\""))
    }

    @Test("every_argument needs at least one argument")
    func everyArgument() throws {
        var ruleSet: RuleSet = try base()
        ruleSet.simpleRules = [SimpleRule(id: "t.quiet", level: .normal, pattern: "tool", description: "x", everyArgument: ["-q"])]
        let book: RuleBook = try RuleBook(ruleSet)
        #expect(book.matchSimpleRules(["tool"]).isEmpty)
        #expect(book.matchSimpleRules(["tool", "-q"]).count == 1)
        #expect(book.matchSimpleRules(["tool", "-q", "x"]).isEmpty)
    }
}
