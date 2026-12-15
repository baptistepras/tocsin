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
            if language != oldValue { table = Localizer.load(language) }
        }
    }
    private var table: StringsTable
    @ObservationIgnored private let english: StringsTable

    init(language: Settings.Language) {
        self.language = language
        english = Localizer.load(.english)
        table = language == .english ? english : Localizer.load(language)
    }

    func tr(_ key: String) -> String {
        table[key] ?? english[key] ?? key
    }

    func tr(_ key: String, _ arguments: any CVarArg...) -> String {
        String(format: tr(key), locale: Locale(identifier: language.rawValue), arguments: arguments)
    }

    /// `<language>.lproj/Localizable.strings` in the app bundle, or, in a debug build run outside a bundle, in the
    /// repository's `Resources` folder.
    private static func load(_ language: Settings.Language) -> StringsTable {
        var folders: [URL] = Bundle.main.resourceURL.map { [$0] } ?? []
        #if DEBUG
        folders.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources"))
        #endif
        for folder in folders {
            let path: String = folder.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings").path
            if let table = try? StringsTable(contentsOf: path) { return table }
        }
        return StringsTable()
    }
}
