import Foundation

/// Turns a tool call plus its context into a level and the matches that explain it (SPEC 4 and 5).
public struct Classifier: Sendable {
    public let rules: RuleBook
    public let fileSystem: any FileSystemProbe
    /// Script patterns; nil means the compiled-in defaults, loaded only when a command may run a script.
    public let scripts: ScriptCatalog?
    /// Asked only for `kill` with a process id, to find Tocsin.
    public let processes: any ProcessProbe
    /// Times the script inspection budget.
    public let clock: any InspectionClock

    public init(rules: RuleBook, fileSystem: any FileSystemProbe = LocalFileSystem(), scripts: ScriptCatalog? = nil,
                processes: any ProcessProbe = LocalProcesses(), clock: any InspectionClock = UptimeClock()) {
        self.rules = rules
        self.fileSystem = fileSystem
        self.scripts = scripts
        self.processes = processes
        self.clock = clock
    }

    /// Classifies one tool call.
    public func classify(_ call: ToolCall, context: ClassificationContext) -> Classification {
        let environment: ClassifierEnvironment = ClassifierEnvironment(rules: rules, fileSystem: fileSystem, context: context,
                                                                       scripts: scripts, processes: processes, clock: clock)
        var findings: Findings = Findings()
        var journal: Journal = .none
        switch call {
        case .bash(let command, let runInBackground):
            journal = .commands
            var analyzer: ShellAnalyzer = ShellAnalyzer(environment: environment, findings: findings)
            analyzer.analyze(source: command, cwd: environment.cwd, depth: 0, background: runInBackground ? "run_in_background" : nil)
            findings = analyzer.findings
        case .fileEdit(_, let path):
            journal = .filesAndWeb
            environment.checkWrite(environment.absolute(path), culprit: path, into: &findings)
        case .read(let path):
            if environment.isSecret(environment.absolute(path), mustExist: false) {
                environment.addSecretRead(culprit: path, into: &findings)
            }
        case .search(_, let path):
            let root: String = path.map { environment.absolute($0) } ?? environment.cwd
            if environment.isSecret(root, mustExist: false) {
                environment.addSecretRead(culprit: path ?? ".", into: &findings)
            } else {
                environment.checkSecretSearch(root: root, culprit: path ?? ".", into: &findings)
            }
        case .webFetch, .webSearch:
            journal = .filesAndWeb
        case .other:
            break
        }
        if journal == .none, !findings.matches.isEmpty { journal = .filesAndWeb }
        let level: Level = findings.matches.map(\.level).max() ?? .normal
        return Classification(level: level, matches: findings.matches, journal: journal, project: environment.project,
                              usesSudo: findings.usesSudo, runsInBackground: findings.runsInBackground)
    }

    /// Shortcut for a shell command.
    public func classify(command: String, context: ClassificationContext) -> Classification {
        classify(.bash(command: command, runInBackground: false), context: context)
    }
}

/// Matches collected during one classification, without duplicates.
struct Findings {
    private(set) var matches: [RuleMatch] = []
    private var seen: Set<RuleMatch> = []
    var usesSudo: Bool = false
    var runsInBackground: Bool = false

    /// Records a match once.
    mutating func add(_ match: RuleMatch) {
        if seen.insert(match).inserted { matches.append(match) }
    }
}

/// Everything prepared once per classification: project, expanded path lists and helpers on paths.
struct ClassifierEnvironment {
    let rules: RuleBook
    /// The classifier's file system, behind a cache that lives as long as this environment.
    let fileSystem: CachedFileSystem
    let cwd: String
    let home: String
    let temporary: String?
    /// `$TMPDIR` as the shell would paste it (macOS ends it with a slash).
    let temporaryVariable: String?
    let project: Project
    let safePaths: PathSet
    let secretPaths: PathSet
    let secretExceptions: PathSet
    let personalConfigPaths: PathSet
    let protectedPaths: PathSet
    let processes: any ProcessProbe
    /// The files script inspection read for this command, and its budgets.
    let inspection: InspectionBudget
    private let scriptsOverride: ScriptCatalog?

    init(rules: RuleBook, fileSystem: any FileSystemProbe, context: ClassificationContext, scripts: ScriptCatalog? = nil,
         processes: any ProcessProbe = FixedProcesses(), clock: any InspectionClock = UptimeClock()) {
        self.rules = rules
        self.processes = processes
        inspection = InspectionBudget(limits: rules.inspectionLimits, clock: clock)
        let fileSystem: CachedFileSystem = CachedFileSystem(fileSystem)
        self.fileSystem = fileSystem
        scriptsOverride = scripts
        let home: String = PathTools.normalize(context.home)
        let cwd: String = PathTools.normalize(PathTools.absolute(context.cwd, from: home))
        self.cwd = cwd
        self.home = home
        self.temporary = context.temporaryDirectory.map(PathTools.normalize)
        temporaryVariable = context.temporaryDirectory
        if let root = context.projectRoot {
            project = Project(root: fileSystem.resolve(PathTools.normalize(root)))
        } else {
            project = Project.detect(cwd: cwd, fileSystem: fileSystem)
        }
        safePaths = PathSet(rules.safePaths, home: home, temporary: temporary, fileSystem: fileSystem)
        secretPaths = PathSet(rules.secretPaths, home: home, temporary: temporary, fileSystem: fileSystem)
        secretExceptions = PathSet(rules.secretExceptions, home: home, temporary: temporary, fileSystem: fileSystem)
        personalConfigPaths = PathSet(rules.personalConfigPaths, home: home, temporary: temporary, fileSystem: fileSystem)
        protectedPaths = PathSet(rules.protectedPaths, home: home, temporary: temporary, fileSystem: fileSystem)
    }

    /// The script patterns in use.
    var scripts: ScriptCatalog? { scriptsOverride ?? ScriptCatalog.defaults }

    /// A path as shown in culprits: relative inside the working directory, `~/…` inside the home folder.
    func display(_ path: String) -> String {
        if PathTools.isInside(path, cwd), path != cwd { return String(path.dropFirst(cwd == "/" ? 1 : cwd.count + 1)) }
        if PathTools.isInside(path, home), path != home { return "~/" + path.dropFirst(home.count + 1) }
        return path
    }

    /// An absolute, normalized path: `~` expanded, relative paths taken from `cwd`.
    func absolute(_ path: String, from directory: String? = nil) -> String {
        var text: String = path
        if text == "~" { text = home } else if text.hasPrefix("~/") { text = home + text.dropFirst() }
        return PathTools.normalize(PathTools.absolute(text, from: directory ?? cwd))
    }

    /// The path with symlinks resolved (through its deepest existing parent).
    func resolved(_ path: String) -> String {
        fileSystem.resolve(path)
    }

    /// Adds a match for a smart rule when it is enabled, at the level the rules give it.
    func addSmart(_ id: String, culprit: String, note: String? = nil, into findings: inout Findings) {
        guard let rule = rules.enabledSmartRule(id) else { return }
        findings.add(RuleMatch(ruleID: id, level: rule.level, culprit: culprit, note: note, isLocked: rule.locked == true || id == SmartRuleCatalog.toolProtection))
    }

    /// Checks a written, moved or deleted path: tool protection, personal config and outside-project writes.
    func checkWrite(_ path: String, culprit: String, into findings: inout Findings) {
        let real: String = resolved(path)
        let isProtected: Bool = protectedPaths.contains(path) || protectedPaths.contains(real)
            || !protectedPaths.locations(below: real).isEmpty || !protectedPaths.locations(below: path).isEmpty
        if isProtected {
            addSmart(SmartRuleCatalog.toolProtection, culprit: culprit, into: &findings)
        }
        if personalConfigPaths.contains(path) || personalConfigPaths.contains(real) {
            addSmart(SmartRuleCatalog.personalConfig, culprit: culprit, into: &findings)
        }
        if !PathTools.isInside(real, project.root), !isSafe(real) {
            addSmart(SmartRuleCatalog.outsideProject, culprit: culprit, into: &findings)
        }
    }

    /// Whether a resolved path is in a safe location (writes there are neither outside nor overwrites).
    func isSafe(_ real: String) -> Bool {
        safePaths.contains(real)
    }

    /// Checks whether writing to the path replaces an existing file.
    func checkOverwrite(_ path: String, culprit: String, into findings: inout Findings) {
        let real: String = resolved(path)
        guard !isSafe(real), fileSystem.kind(of: real) == .file else { return }
        addSmart(SmartRuleCatalog.overwrite, culprit: culprit, into: &findings)
    }

    /// Whether the path is a secret: under a secret location, or a file whose name matches a secret name.
    /// With `mustExist`, only paths that exist count (a command cannot read a missing secret).
    func isSecret(_ path: String, mustExist: Bool) -> Bool {
        let real: String = resolved(path)
        if secretPaths.location(covering: path) != nil || secretPaths.location(covering: real) != nil {
            if secretExceptions.matchesName(path) || secretExceptions.matchesName(real) { return false }
            return !mustExist || fileSystem.kind(of: real) != nil
        }
        if secretPaths.matchesName(path) || secretPaths.matchesName(real) {
            if secretExceptions.matchesName(path) || secretExceptions.matchesName(real) { return false }
            return !mustExist || fileSystem.kind(of: real) == .file
        }
        return false
    }

    /// Records an explicit secret read.
    func addSecretRead(culprit: String, into findings: inout Findings) {
        addSmart(SmartRuleCatalog.secretRead, culprit: culprit, into: &findings)
    }

    /// Yellow "may read secrets" when a recursive search or listing starts in a folder holding a secret:
    /// a secret location below it, or a secret file directly inside it (shallow on purpose).
    func checkSecretSearch(root: String, culprit: String, into findings: inout Findings) {
        let real: String = resolved(root)
        guard fileSystem.kind(of: real) == .directory else { return }
        var holdsSecret: Bool = secretPaths.locations(below: real).contains { fileSystem.kind(of: $0) != nil }
        if !holdsSecret {
            let names: [Glob] = secretPaths.singleNames
            holdsSecret = fileSystem.entries(of: real).contains { entry in
                let path: String = real == "/" ? "/" + entry : real + "/" + entry
                return names.contains { $0.matches(entry) } && !secretExceptions.matchesName(path)
                    && fileSystem.kind(of: path) == .file
            }
        }
        if holdsSecret {
            addSmart(SmartRuleCatalog.secretSearch, culprit: culprit, note: "may read secrets", into: &findings)
        }
    }
}
