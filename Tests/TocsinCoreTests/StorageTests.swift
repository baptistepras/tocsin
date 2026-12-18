@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// A fresh folder under the system's temporary directory, removed by `remove()`.
private struct Scratch {
    let path: String

    init() {
        path = PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-tests-" + UUID().uuidString
    }

    func file(_ name: String) -> String { path + "/" + name }

    func write(_ text: String, to name: String) throws {
        try AtomicFile.write(Data(text.utf8), to: file(name))
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

private func permissions(_ path: String) -> mode_t {
    var info: stat = stat()
    _ = lstat(path, &info)
    return info.st_mode & 0o777
}

@Suite("Storage: layout and atomic files")
struct StorageFileTests {
    @Test("Every file has its place under Application Support")
    func layout() {
        let layout: StorageLayout = StorageLayout.standard(home: "/Users/user/")
        #expect(layout.root == "/Users/user/Library/Application Support/Tocsin")
        #expect(layout.settingsFile == layout.root + "/settings.json")
        #expect(layout.allowlistFile == layout.root + "/allowlist.json")
        #expect(layout.rulesFile == layout.root + "/rules.json")
        #expect(layout.socket == layout.root + "/tocsin.sock")
        #expect(layout.hookBinary == layout.root + "/bin/tocsin-hook")
        #expect(layout.unhookScript == layout.root + "/bin/tocsin-unhook")
        // Under the 104-byte limit of a Unix socket path, even for a long user name
        #expect(StorageLayout.standard(home: "/Users/" + String(repeating: "u", count: 32)).socket.utf8.count < 104)
    }

    @Test("Journals rotate by month, in the given time zone")
    func monthlyFolders() throws {
        let layout: StorageLayout = StorageLayout(root: "/x")
        let date: Date = try #require(ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z"))
        #expect(layout.monthlyLogFolder(for: date, timeZone: try #require(TimeZone(identifier: "UTC"))) == "/x/logs/2026-12")
        #expect(layout.monthlyLogFolder(for: date, timeZone: try #require(TimeZone(identifier: "Europe/Paris"))) == "/x/logs/2027-01")
    }

    @Test("Folders are created for the user only, and existing ones are kept")
    func folders() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let layout: StorageLayout = StorageLayout(root: scratch.file("a/b/Tocsin"))
        try layout.createFolders()
        try layout.createFolders()
        for folder in [layout.root, layout.logsFolder, layout.binFolder] {
            #expect(LocalFileSystem().kind(of: folder) == .directory)
        }
        #expect(permissions(layout.root) == 0o700)
        try scratch.write("x", to: "file")
        #expect(throws: StorageError.self) { try AtomicFile.createFolder(scratch.file("file/sub")) }
    }

    @Test("A write replaces the file whole, readable by the user only, and leaves no temporary file")
    func atomicWrite() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let path: String = scratch.file("deep/settings.json")
        try AtomicFile.write(Data("first".utf8), to: path)
        try AtomicFile.write(Data("second, longer".utf8), to: path)
        #expect(AtomicFile.read(path, limit: 100) == .contents(Data("second, longer".utf8)))
        #expect(permissions(path) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.file("deep")) == ["settings.json"])
        #expect(AtomicFile.read(path, limit: 4) == .tooLarge(14))
        #expect(AtomicFile.read(scratch.file("missing"), limit: 100) == .missing)
    }

    @Test("A symlink is replaced, not followed")
    func symlink() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        try scratch.write("outside", to: "target")
        try FileManager.default.createSymbolicLink(atPath: scratch.file("link"), withDestinationPath: scratch.file("target"))
        try AtomicFile.write(Data("new".utf8), to: scratch.file("link"))
        #expect(AtomicFile.read(scratch.file("target"), limit: 100) == .contents(Data("outside".utf8)))
        #expect(LocalFileSystem().symlinkTarget(of: scratch.file("link")) == nil)
    }

    @Test("A failed write changes nothing and leaves no temporary file")
    func failedWrite() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        try scratch.write("keep", to: "settings.json")
        try FileManager.default.createDirectory(atPath: scratch.file("folder"), withIntermediateDirectories: true)
        // rename cannot replace a non-empty folder with a file
        try scratch.write("x", to: "folder/inside")
        #expect(throws: StorageError.self) { try AtomicFile.write(Data("new".utf8), to: scratch.file("folder")) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).sorted() == ["folder", "settings.json"])
        #expect(AtomicFile.read(scratch.file("settings.json"), limit: 100) == .contents(Data("keep".utf8)))
    }

    @Test("Readers never see a half-written file while it is replaced")
    func concurrentReaders() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let path: String = scratch.file("allowlist.json")
        let versions: [Data] = (0..<50).map { Data(("{\"n\": \($0), \"pad\": \"" + String(repeating: "x", count: 20_000 * ($0 % 3 + 1)) + "\"}").utf8) }
        try AtomicFile.write(versions[0], to: path)
        let failures: Counter = Counter()
        DispatchQueue.concurrentPerform(iterations: 9) { worker in
            if worker == 0 {
                for data in versions { try? AtomicFile.write(data, to: path) }
                return
            }
            for _ in 0..<200 {
                guard case .contents(let data) = AtomicFile.read(path, limit: 1 << 20),
                      (try? JSONSerialization.jsonObject(with: data)) != nil else {
                    failures.increment()
                    continue
                }
            }
        }
        #expect(failures.value == 0)
    }
}

/// A thread-safe count for the concurrency test.
private final class Counter: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var count: Int = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite("Storage: settings")
struct SettingsTests {
    @Test("The compiled-in copy matches Data/settings.json (run make embed after editing Data/)")
    func embeddedCopy() throws {
        let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let onDisk: String = try String(contentsOf: root.appendingPathComponent("Data/settings.json"), encoding: .utf8)
        #expect(onDisk.trimmingCharacters(in: .newlines) == EmbeddedData.settingsJSON.trimmingCharacters(in: .newlines))
    }

    @Test("The defaults set every key, within its range, as SPEC 7 and 10 ask")
    func defaults() throws {
        // Strict decoding: every key must be present and valid
        let strict: Settings = try JSONDecoder().decode(Settings.self, from: Data(EmbeddedData.settingsJSON.utf8))
        let defaults: Settings = Settings.defaults
        #expect(strict == defaults)
        #expect(defaults.language == nil && !defaults.onboardingCompleted)
        #expect(defaults.launchAtLogin && defaults.dockIcon && defaults.desktopIcon && !defaults.menuBarIcon && !defaults.redSound)
        #expect(!defaults.protectionsOff, "protections are on by default")
        #expect(defaults.banners.yellowSeconds == 5 && defaults.banners.orangeSeconds == 5)
        #expect(defaults.banners.redTimeoutSeconds == 120 && defaults.redBlockingSeconds == 120)
        #expect(defaults.banners.maxVisible == 3)
        #expect(defaults.logs.retention == LogDuration(value: 6, unit: .months))
        #expect(!defaults.logs.compress && defaults.logs.compressAfter == LogDuration(value: 7, unit: .days))
        #expect([defaults.banners.colors.red, defaults.banners.colors.orange, defaults.banners.colors.yellow].allSatisfy(LevelColors.isColor))
    }

    @Test("Settings round-trip, unset values included")
    func roundTrip() throws {
        var settings: Settings = Settings.defaults
        settings.language = .french
        settings.banners.position = .custom
        settings.banners.customOrigin = Settings.Point(x: 0.25, y: 0.75)
        settings.banners.colors.red = "#aa0000"
        settings.desktopIconPosition = Settings.Point(x: 40, y: 900)
        #expect(try Settings(json: try settings.jsonData()) == settings)
        let text: String = String(decoding: try Settings.defaults.jsonData(), as: UTF8.self)
        #expect(text.contains("\"language\" : null"))
    }

    @Test("Bad values keep their default and the rest of the file is kept")
    func lenient() throws {
        let json: String = """
        {"language": "de", "dock_icon": false, "menu_bar_icon": "yes", "future_key": 1,
         "banners": {"yellow_seconds": -3, "orange_seconds": 99999, "red_timeout_seconds": 0, "max_visible": 0,
                     "position": "middle", "width": 5000, "custom_origin": {"x": 2, "y": 0.5}, "screen": "DELL U2720Q",
                     "colors": {"red": "red", "orange": "#00FF00", "yellow": 12}},
         "logs": "forever"}
        """
        let settings: Settings = try Settings(json: Data(json.utf8))
        let defaults: Settings = Settings.defaults
        #expect(settings.language == defaults.language)
        #expect(!settings.dockIcon)
        #expect(settings.menuBarIcon == defaults.menuBarIcon)
        #expect(settings.banners.yellowSeconds == 0)
        #expect(settings.banners.orangeSeconds == BannerSettings.secondsRange.upperBound)
        #expect(settings.banners.redTimeoutSeconds == 0 && settings.redBlockingSeconds == Settings.maxRedTimeoutSeconds)
        #expect(settings.banners.maxVisible == 1)
        #expect(settings.banners.position == defaults.banners.position)
        #expect(settings.banners.width == BannerSettings.widthRange.upperBound)
        #expect(settings.banners.customOrigin == defaults.banners.customOrigin)
        #expect(settings.banners.screen == "DELL U2720Q")
        #expect(settings.banners.colors == LevelColors(red: defaults.banners.colors.red, orange: "#00FF00", yellow: defaults.banners.colors.yellow))
        #expect(settings.logs == defaults.logs)
    }

    @Test("An explicit null is kept; an empty object gives the defaults")
    func nulls() throws {
        #expect(try Settings(json: Data("{}".utf8)) == Settings.defaults)
        var chosen: Settings = Settings.defaults
        chosen.language = .english
        let reread: Settings = try Settings(json: Data(#"{"language": null}"#.utf8))
        #expect(reread.language == nil)
        #expect(try Settings(json: Data(#"{"language": "en"}"#.utf8)) == chosen)
    }
}

@Suite("Storage: loading with fallbacks")
struct StorageLoadTests {
    @Test("Missing files give the defaults, with no issue")
    func missing() {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.path))
        let settings: Loaded<Settings> = files.loadSettings()
        #expect(settings.value == Settings.defaults && settings.issue == nil)
        let allowlist: Loaded<Allowlist> = files.loadAllowlist()
        #expect(allowlist.value.entries.isEmpty && allowlist.issue == nil)
        let rules: Loaded<RuleBook> = files.loadRules()
        #expect(rules.issue == nil && rules.value.ruleSet == (try? RuleBook.loadDefaults())?.ruleSet)
    }

    @Test("Damaged files give the defaults with an issue, and stay on disk", arguments: ["", "{", "[1, 2]", "null", "\u{0}\u{1}binary"])
    func damaged(_ content: String) throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.path))
        for name in ["settings.json", "allowlist.json", "rules.json"] {
            try scratch.write(content, to: name)
        }
        let settings: Loaded<Settings> = files.loadSettings()
        #expect(settings.value == Settings.defaults)
        #expect(settings.issue?.hasPrefix("settings.json could not be read") == true)
        let allowlist: Loaded<Allowlist> = files.loadAllowlist()
        #expect(allowlist.value.entries.isEmpty && allowlist.issue != nil)
        let rules: Loaded<RuleBook> = files.loadRules()
        #expect(rules.value.ruleSet == (try? RuleBook.loadDefaults())?.ruleSet && rules.issue != nil)
        #expect(AtomicFile.read(scratch.file("settings.json"), limit: 100) == .contents(Data(content.utf8)))
    }

    @Test("A file too large is not read; a folder in place of a file counts as missing")
    func oddFiles() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.path))
        try AtomicFile.write(Data(count: TocsinFiles.maxFileBytes + 1), to: files.layout.settingsFile)
        #expect(files.loadSettings().issue?.contains("too large") == true)
        try AtomicFile.createFolder(files.layout.allowlistFile)
        let allowlist: Loaded<Allowlist> = files.loadAllowlist()
        #expect(allowlist.value.entries.isEmpty && allowlist.issue == nil)
    }

    @Test("What the app saves, the hook reads back")
    func saveAndLoad() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.file("Tocsin")))
        var settings: Settings = Settings.defaults
        settings.banners.redTimeoutSeconds = 300
        try files.save(settings)
        #expect(files.loadSettings().value.redBlockingSeconds == 300)

        let entry: AllowEntry = AllowEntry(id: "a", scope: .ruleEverywhere, ruleID: "git.push", command: nil, reasons: nil, projectRoot: nil,
                                           createdAt: Date(timeIntervalSince1970: 1_800_000_000), useCount: 2, lastUsedAt: nil)
        try files.save(Allowlist(entries: [entry]))
        #expect(files.loadAllowlist().value.entries == [entry])

        var ruleSet: RuleSet = try RuleBook.loadDefaults().ruleSet
        ruleSet.simpleRules.removeAll { $0.id == "git.push" }
        try files.save(ruleSet)
        let rules: Loaded<RuleBook> = files.loadRules()
        #expect(rules.issue == nil && rules.value.ruleSet == ruleSet)
        try files.resetRules()
        try files.resetRules()
        #expect(files.loadRules().value.ruleSet == (try RuleBook.loadDefaults()).ruleSet)
    }

    @Test("An edited draft is saved, read back in full by the app and the hook, and gives the same results")
    func savedDraft() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.file("Tocsin")))
        var draft: RuleDraft = RuleDraft.defaults
        draft.move("git.push", to: .yellow)
        try draft.addSimpleRule(pattern: "terraform apply", level: .red, description: "")
        draft.setEnabled(smartRule: SmartRuleCatalog.background, false)
        try draft.addPath("~/scratch", to: .safe)
        try files.save(draft.ruleSet)
        for check in [RuleCheck.full, .fast] {
            let loaded: Loaded<RuleBook> = files.loadRules(check: check)
            #expect(loaded.issue == nil)
            #expect(RuleDraft(loaded.value.ruleSet) == draft)
        }
    }

    @Test("A rule set that fails the full check is never written")
    func invalidRules() throws {
        let scratch: Scratch = Scratch()
        defer { scratch.remove() }
        let files: TocsinFiles = TocsinFiles(layout: StorageLayout(root: scratch.path))
        var ruleSet: RuleSet = try RuleBook.loadDefaults().ruleSet
        ruleSet.simpleRules.append(ruleSet.simpleRules[0])
        #expect(throws: RuleSetError.self) { try files.save(ruleSet) }
        #expect(AtomicFile.read(files.layout.rulesFile, limit: 100) == .missing)
    }
}
