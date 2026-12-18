import Foundation
import Observation
import TocsinCore

/// The interface strings, in the language chosen in Tocsin. Views that read them update as soon as the language
/// changes, with no restart. A key missing from a language falls back to English, then to the key itself.
@MainActor
@Observable
final class Localizer {
    var language: Settings.Language {
        didSet {
            if language != oldValue {
                table = Localizer.load(language)
                rules = Localizer.load(language, file: "Rules")
            }
        }
    }
    private var table: StringsTable
    /// Descriptions of the built-in rules in this language (none in English, where the rules' own text is used).
    private var rules: StringsTable
    @ObservationIgnored private let english: StringsTable

    init(language: Settings.Language) {
        self.language = language
        english = Localizer.load(.english)
        table = language == .english ? english : Localizer.load(language)
        rules = Localizer.load(language, file: "Rules")
    }

    /// The locale of the chosen language, for dates and numbers.
    var locale: Locale { Locale(identifier: language.rawValue) }

    func tr(_ key: String) -> String {
        table[key] ?? english[key] ?? key
    }

    func tr(_ key: String, _ arguments: any CVarArg...) -> String {
        String(format: tr(key), locale: Locale(identifier: language.rawValue), arguments: arguments)
    }

    /// Like `tr`, with the key's `.one` form when `count` is singular in this language (1, and 0 in French).
    func tr(_ key: String, count: Int, _ arguments: any CVarArg...) -> String {
        let singular: Bool = count == 1 || (count == 0 && language == .french)
        let chosen: String = singular && (table[key + ".one"] ?? english[key + ".one"]) != nil ? key + ".one" : key
        return String(format: tr(chosen), locale: Locale(identifier: language.rawValue), arguments: arguments)
    }

    func levelName(_ level: Level) -> String {
        switch level {
        case .red: self.tr("level.red")
        case .orange: self.tr("level.orange")
        case .yellow: self.tr("level.yellow")
        case .normal: self.tr("level.normal")
        }
    }

    /// A rule's description in this language, unless it is not the built-in text (a rule added or edited by hand).
    func ruleDescription(id: String, _ description: String) -> String {
        guard Localizer.builtInDescriptions[id] == description else { return description }
        return rules[id] ?? description
    }

    private static let builtInDescriptions: [String: String] = {
        let ruleSet: RuleSet = RuleDraft.defaults.ruleSet
        let pairs: [(String, String)] = (ruleSet.simpleRules + LockedRules.simpleRules).map { ($0.id, $0.description) }
            + ruleSet.smartRules.map { ($0.id, $0.description) }
        return Dictionary(pairs) { first, _ in first }
    }()

    /// `<language>.lproj/<file>.strings` in the app bundle, or, in a debug build run outside a bundle, in the
    /// repository's `Resources` folder.
    private static func load(_ language: Settings.Language, file: String = "Localizable") -> StringsTable {
        var folders: [URL] = Bundle.main.resourceURL.map { [$0] } ?? []
        #if DEBUG
        folders.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources"))
        #endif
        for folder in folders {
            let path: String = folder.appendingPathComponent("\(language.rawValue).lproj/\(file).strings").path
            if let table = try? StringsTable(contentsOf: path) { return table }
        }
        return StringsTable()
    }
}
