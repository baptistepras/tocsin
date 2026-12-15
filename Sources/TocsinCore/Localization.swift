import Foundation

/// The strings of one `Localizable.strings` file. The app looks them up itself instead of going through
/// `Bundle.localizedString`, so the language can change while it runs.
public struct StringsTable: Sendable, Equatable {
    public let strings: [String: String]

    public init(strings: [String: String] = [:]) {
        self.strings = strings
    }

    /// Reads a `.strings` file (UTF-8 or UTF-16). Throws when it is not one.
    public init(contentsOf path: String) throws {
        let data: Data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let strings = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        self.strings = strings
    }

    public subscript(key: String) -> String? {
        strings[key]
    }
}

extension Settings.Language {
    /// The language to show: the one chosen in Tocsin, else the first of the system's preferred languages that
    /// Tocsin has (`fr-CA` counts as French), else English.
    public static func resolved(chosen: Settings.Language?, preferred: [String] = Locale.preferredLanguages) -> Settings.Language {
        if let chosen { return chosen }
        for identifier in preferred {
            let code: Substring = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? ""
            if let language = Settings.Language(rawValue: code.lowercased()) { return language }
        }
        return .english
    }

    /// The language's name in that language, as language menus show it.
    public var nativeName: String {
        switch self {
        case .english: "English"
        case .french: "Français"
        }
    }
}
