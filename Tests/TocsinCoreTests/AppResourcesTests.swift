@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let repository: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

private func strings(_ language: Settings.Language) throws -> StringsTable {
    try StringsTable(contentsOf: repository.appendingPathComponent("Resources/\(language.rawValue).lproj/Localizable.strings").path)
}

/// The `%@`, `%d`… placeholders of a string, in order.
private func placeholders(_ text: String) -> [String] {
    let expression: NSRegularExpression = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?[@dfs]")
    return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
}

@Suite("App resources")
struct AppResourcesTests {
    @Test("English and French have the same keys, no empty text and the same placeholders")
    func parity() throws {
        let english: StringsTable = try strings(.english)
        let french: StringsTable = try strings(.french)
        #expect(!english.strings.isEmpty)
        #expect(Set(english.strings.keys) == Set(french.strings.keys))
        for (key, text) in english.strings {
            let translation: String = try #require(french[key])
            #expect(!text.isEmpty && !translation.isEmpty, "\(key)")
            #expect(placeholders(text) == placeholders(translation), "\(key)")
        }
    }

    @Test("French describes every built-in rule, and only those")
    func ruleDescriptions() throws {
        let table: StringsTable = try StringsTable(contentsOf: repository.appendingPathComponent("Resources/fr.lproj/Rules.strings").path)
        let ruleSet: RuleSet = RuleDraft.defaults.ruleSet
        let ids: [String] = ruleSet.simpleRules.map(\.id) + ruleSet.smartRules.map(\.id) + LockedRules.simpleRules.map(\.id)
        #expect(Set(table.strings.keys) == Set(ids))
        #expect(table.strings.values.allSatisfy { !$0.isEmpty })
    }

    @Test("Every key the app looks up exists, and every key is used (a count also uses the key's .one form)")
    func keysUsed() throws {
        let english: StringsTable = try strings(.english)
        let sources: URL = repository.appendingPathComponent("Sources/Tocsin")
        let files: [URL] = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        let expression: NSRegularExpression = try NSRegularExpression(pattern: #"\.tr\("([^"]+)"(, count:)?"#)
        var used: Set<String> = []
        for file in files {
            let text: String = try String(contentsOf: file, encoding: .utf8)
            for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key: String = (text as NSString).substring(with: match.range(at: 1))
                used.insert(key)
                if match.range(at: 2).location != NSNotFound { used.insert(key + ".one") }
            }
        }
        #expect(used.subtracting(english.strings.keys).isEmpty, "missing: \(used.subtracting(english.strings.keys).sorted())")
        #expect(Set(english.strings.keys).subtracting(used).isEmpty, "unused: \(Set(english.strings.keys).subtracting(used).sorted())")
    }

    @Test("Info.plist names the app, its identifier and languages, and starts it without a Dock icon")
    func infoPlist() throws {
        let template: String = try String(contentsOf: repository.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
        #expect(template.contains("__VERSION__"))
        let data: Data = Data(template.replacingOccurrences(of: "__VERSION__", with: "1.2.3").utf8)
        let plist: [String: Any] = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleIdentifier"] as? String == Tocsin.bundleIdentifier)
        #expect(plist["CFBundleExecutable"] as? String == "Tocsin")
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
        #expect(plist["CFBundleShortVersionString"] as? String == "1.2.3")
        #expect(plist["CFBundleLocalizations"] as? [String] == Settings.Language.allCases.map(\.rawValue))
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(plist["LSUIElement"] as? Bool == true)
        // make_app.sh reads the version from this line
        let constants: String = try String(contentsOf: repository.appendingPathComponent("Sources/TocsinCore/Tocsin.swift"), encoding: .utf8)
        #expect(constants.contains("static let version: String = \"\(Tocsin.version)\""))
        let icon: Data = try Data(contentsOf: repository.appendingPathComponent("Resources/AppIcon.icns"))
        #expect(icon.prefix(4) == Data("icns".utf8))
    }

    @Test("The language shown: the one chosen, else the system's first one Tocsin has, else English")
    func language() {
        #expect(Settings.Language.resolved(chosen: .english, preferred: ["fr-FR"]) == .english)
        #expect(Settings.Language.resolved(chosen: nil, preferred: ["fr-CA", "en-US"]) == .french)
        #expect(Settings.Language.resolved(chosen: nil, preferred: ["de-DE", "FR", "en"]) == .french)
        #expect(Settings.Language.resolved(chosen: nil, preferred: ["zh-Hans_CN", "en_GB"]) == .english)
        #expect(Settings.Language.resolved(chosen: nil, preferred: ["de"]) == .english)
        #expect(Settings.Language.resolved(chosen: nil, preferred: []) == .english)
        #expect(Settings.Language.french.nativeName == "Français")
    }

    @Test("A file that is not a strings table is refused")
    func invalidTable() throws {
        let path: String = PathTools.normalize(NSTemporaryDirectory()) + "/strings-" + UUID().uuidString.prefix(8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data("\"a\" = ;".utf8).write(to: URL(fileURLWithPath: path))
        #expect(throws: (any Error).self) { try StringsTable(contentsOf: path) }
        #expect(throws: (any Error).self) { try StringsTable(contentsOf: path + "-missing") }
    }
}
