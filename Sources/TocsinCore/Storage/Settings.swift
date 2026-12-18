import Foundation

/// The app's settings (SPEC 10), stored in `settings.json`. The defaults come from `Data/settings.json`.
///
/// Reading is forgiving: a missing, mistyped or invalid value keeps its default and the other values are kept,
/// and numbers outside their range are brought back into it.
public struct Settings: Codable, Sendable, Equatable {
    public static let currentVersion: Int = 1
    /// The longest red block: Claude Code's hook timeout (86400 s, set at install) minus a minute to answer in time.
    public static let maxRedTimeoutSeconds: Int = 86_340

    public var version: Int
    /// Nil until chosen on the first launch.
    public var language: Language?
    public var onboardingCompleted: Bool
    public var launchAtLogin: Bool
    public var dockIcon: Bool
    public var desktopIcon: Bool
    /// Where the desktop icon was dragged, in screen points; nil for the default place.
    public var desktopIconPosition: Point?
    public var menuBarIcon: Bool
    public var redSound: Bool
    /// Red calls no longer block: they get a banner like a yellow one and are logged as before. Tool protection
    /// still blocks, so Tocsin cannot be switched off behind your back. Off by default.
    public var protectionsOff: Bool
    public var banners: BannerSettings
    public var logs: LogSettings

    public enum Language: String, Codable, Sendable, CaseIterable {
        case english = "en"
        case french = "fr"
    }

    public struct Point: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    enum CodingKeys: String, CodingKey {
        case version, language, banners, logs
        case onboardingCompleted = "onboarding_completed"
        case launchAtLogin = "launch_at_login"
        case dockIcon = "dock_icon"
        case desktopIcon = "desktop_icon"
        case desktopIconPosition = "desktop_icon_position"
        case menuBarIcon = "menu_bar_icon"
        case redSound = "red_sound"
        case protectionsOff = "protections_off"
    }

    /// The compiled-in defaults. They are checked in full by the tests, so failing here is a build mistake.
    public static let defaults: Settings = {
        do {
            return try JSONDecoder().decode(Settings.self, from: Data(EmbeddedData.settingsJSON.utf8))
        } catch {
            preconditionFailure("Data/settings.json does not decode: \(error)")
        }
    }()

    /// Reads a settings file over the defaults. Throws only when the file is not a JSON object at all.
    public init(json: Data) throws {
        let decoder: JSONDecoder = JSONDecoder()
        decoder.userInfo[Settings.baseKey] = Settings.defaults
        self = try decoder.decode(Settings.self, from: json)
    }

    /// Writes the settings as pretty, stable JSON; unset values are written as null.
    public func jsonData() throws -> Data {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// The red blocking timeout in seconds, with 0 ("as long as possible") made concrete.
    public var redBlockingSeconds: Int {
        banners.redTimeoutSeconds == 0 ? Settings.maxRedTimeoutSeconds : banners.redTimeoutSeconds
    }

    /// Set while decoding a user's file: the values that missing or invalid keys keep. Without it (the embedded
    /// defaults), every key is required.
    static let baseKey: CodingUserInfoKey = CodingUserInfoKey(rawValue: "tocsin.settings.base")!

    public init(from decoder: any Decoder) throws {
        let base: Settings? = decoder.userInfo[Settings.baseKey] as? Settings
        let read: LenientReader<CodingKeys> = LenientReader(try decoder.container(keyedBy: CodingKeys.self), lenient: base != nil)
        version = try read.value(.version, else: base?.version)
        language = try read.optional(.language, else: base?.language)
        onboardingCompleted = try read.value(.onboardingCompleted, else: base?.onboardingCompleted)
        launchAtLogin = try read.value(.launchAtLogin, else: base?.launchAtLogin)
        dockIcon = try read.value(.dockIcon, else: base?.dockIcon)
        desktopIcon = try read.value(.desktopIcon, else: base?.desktopIcon)
        desktopIconPosition = try read.optional(.desktopIconPosition, else: base?.desktopIconPosition) { $0.x.isFinite && $0.y.isFinite }
        menuBarIcon = try read.value(.menuBarIcon, else: base?.menuBarIcon)
        redSound = try read.value(.redSound, else: base?.redSound)
        protectionsOff = try read.value(.protectionsOff, else: base?.protectionsOff)
        banners = try read.value(.banners, else: base?.banners)
        logs = try read.value(.logs, else: base?.logs)
    }

    public func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys> = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(language, forKey: .language)
        try container.encode(onboardingCompleted, forKey: .onboardingCompleted)
        try container.encode(launchAtLogin, forKey: .launchAtLogin)
        try container.encode(dockIcon, forKey: .dockIcon)
        try container.encode(desktopIcon, forKey: .desktopIcon)
        try container.encode(desktopIconPosition, forKey: .desktopIconPosition)
        try container.encode(menuBarIcon, forKey: .menuBarIcon)
        try container.encode(redSound, forKey: .redSound)
        try container.encode(protectionsOff, forKey: .protectionsOff)
        try container.encode(banners, forKey: .banners)
        try container.encode(logs, forKey: .logs)
    }
}

/// Banner durations, queue, placement, size and colors (SPEC 7 and 10.2).
public struct BannerSettings: Codable, Sendable, Equatable {
    /// 0 keeps the banner until it is closed.
    public var yellowSeconds: Int
    public var orangeSeconds: Int
    /// How long a red call waits for a decision; 0 means as long as possible.
    public var redTimeoutSeconds: Int
    public var maxVisible: Int
    public var position: Position
    /// For the custom position: the banner's top-left corner as a fraction (0 to 1) of the screen's visible frame.
    public var customOrigin: Settings.Point?
    /// The screen's name; nil for the main screen.
    public var screen: String?
    public var width: Int
    public var height: Int
    public var colors: LevelColors

    public static let secondsRange: ClosedRange<Int> = 0...3600
    public static let maxVisibleRange: ClosedRange<Int> = 1...20
    public static let widthRange: ClosedRange<Int> = 240...1200
    public static let heightRange: ClosedRange<Int> = 60...600

    public enum Position: String, Codable, Sendable, CaseIterable {
        case topLeft = "top-left"
        case topCenter = "top-center"
        case topRight = "top-right"
        case bottomLeft = "bottom-left"
        case bottomCenter = "bottom-center"
        case bottomRight = "bottom-right"
        case custom
    }

    enum CodingKeys: String, CodingKey {
        case position, screen, width, height, colors
        case yellowSeconds = "yellow_seconds"
        case orangeSeconds = "orange_seconds"
        case redTimeoutSeconds = "red_timeout_seconds"
        case maxVisible = "max_visible"
        case customOrigin = "custom_origin"
    }

    public init(from decoder: any Decoder) throws {
        let base: BannerSettings? = (decoder.userInfo[Settings.baseKey] as? Settings)?.banners
        let read: LenientReader<CodingKeys> = LenientReader(try decoder.container(keyedBy: CodingKeys.self), lenient: base != nil)
        yellowSeconds = try read.value(.yellowSeconds, else: base?.yellowSeconds).clamped(to: BannerSettings.secondsRange)
        orangeSeconds = try read.value(.orangeSeconds, else: base?.orangeSeconds).clamped(to: BannerSettings.secondsRange)
        redTimeoutSeconds = try read.value(.redTimeoutSeconds, else: base?.redTimeoutSeconds).clamped(to: 0...Settings.maxRedTimeoutSeconds)
        maxVisible = try read.value(.maxVisible, else: base?.maxVisible).clamped(to: BannerSettings.maxVisibleRange)
        position = try read.value(.position, else: base?.position)
        customOrigin = try read.optional(.customOrigin, else: base?.customOrigin) { (0...1).contains($0.x) && (0...1).contains($0.y) }
        screen = try read.optional(.screen, else: base?.screen)
        width = try read.value(.width, else: base?.width).clamped(to: BannerSettings.widthRange)
        height = try read.value(.height, else: base?.height).clamped(to: BannerSettings.heightRange)
        colors = try read.value(.colors, else: base?.colors)
    }

    public func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys> = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(yellowSeconds, forKey: .yellowSeconds)
        try container.encode(orangeSeconds, forKey: .orangeSeconds)
        try container.encode(redTimeoutSeconds, forKey: .redTimeoutSeconds)
        try container.encode(maxVisible, forKey: .maxVisible)
        try container.encode(position, forKey: .position)
        try container.encode(customOrigin, forKey: .customOrigin)
        try container.encode(screen, forKey: .screen)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(colors, forKey: .colors)
    }
}

/// One color per banner level, written `#RRGGBB`.
public struct LevelColors: Codable, Sendable, Equatable {
    public var red: String
    public var orange: String
    public var yellow: String

    enum CodingKeys: String, CodingKey {
        case red, orange, yellow
    }

    public init(red: String, orange: String, yellow: String) {
        self.red = red
        self.orange = orange
        self.yellow = yellow
    }

    public init(from decoder: any Decoder) throws {
        let base: LevelColors? = (decoder.userInfo[Settings.baseKey] as? Settings)?.banners.colors
        let read: LenientReader<CodingKeys> = LenientReader(try decoder.container(keyedBy: CodingKeys.self), lenient: base != nil)
        red = try read.value(.red, else: base?.red, where: LevelColors.isColor)
        orange = try read.value(.orange, else: base?.orange, where: LevelColors.isColor)
        yellow = try read.value(.yellow, else: base?.yellow, where: LevelColors.isColor)
    }

    /// `#` followed by six hexadecimal digits.
    public static func isColor(_ text: String) -> Bool {
        let bytes: [UInt8] = Array(text.utf8)
        return bytes.count == 7 && bytes[0] == UInt8(ascii: "#") && bytes.dropFirst().allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte | 0x20)
        }
    }
}

/// How long journals are kept, and whether and when older ones are compressed (SPEC 10.4, plan step 8.3).
public struct LogSettings: Codable, Sendable, Equatable {
    public var retention: LogDuration
    public var compress: Bool
    /// How old a day's journals must be to be compressed; used only while `compress` is on.
    public var compressAfter: LogDuration

    enum CodingKeys: String, CodingKey {
        case retention, compress
        case compressAfter = "compress_after"
        /// Before 8.3: the retention in months.
        case retentionMonths = "retention_months"
    }

    public init(retention: LogDuration, compress: Bool, compressAfter: LogDuration) {
        self.retention = retention
        self.compress = compress
        self.compressAfter = compressAfter
    }

    /// Whether compression surely comes before deletion: the longest the delay can be (a month as 31 days) is
    /// shorter than the shortest the retention can be (a month as 28 days).
    public var compressesBeforeDeletion: Bool {
        compressAfter.longestSeconds < retention.shortestSeconds
    }

    /// The compression delay in force: nil when compression is off, or when it would not come before deletion
    /// (a file edited by hand), which turns it off.
    public var effectiveCompressAfter: LogDuration? {
        compress && compressesBeforeDeletion ? compressAfter : nil
    }

    public init(from decoder: any Decoder) throws {
        let base: LogSettings? = (decoder.userInfo[Settings.baseKey] as? Settings)?.logs
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
        let read: LenientReader<CodingKeys> = LenientReader(container, lenient: base != nil)
        let legacy: LogDuration? = ((try? container.decodeIfPresent(Int.self, forKey: .retentionMonths)) ?? nil)
            .map { LogDuration(value: $0, unit: .months) }
        // An older file's retention_months counts when the new key is missing
        retention = try read.value(.retention, else: legacy ?? base?.retention)
        compress = try read.value(.compress, else: base?.compress)
        compressAfter = try read.value(.compressAfter, else: base?.compressAfter)
    }

    public func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys> = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(retention, forKey: .retention)
        try container.encode(compress, forKey: .compress)
        try container.encode(compressAfter, forKey: .compressAfter)
    }
}

/// A duration as the log settings write it: a whole number from 1 to 120 and a unit.
public struct LogDuration: Codable, Sendable, Hashable {
    public enum Unit: String, Codable, Sendable, CaseIterable {
        case hours, days, weeks, months
    }

    public var value: Int
    public var unit: Unit

    public static let valueRange: ClosedRange<Int> = 1...120

    public init(value: Int, unit: Unit) {
        self.value = value.clamped(to: LogDuration.valueRange)
        self.unit = unit
    }

    public init(from decoder: any Decoder) throws {
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
        self.init(value: try container.decode(Int.self, forKey: .value), unit: try container.decode(Unit.self, forKey: .unit))
    }

    /// The shortest this can last, with a month as 28 days and a day as 24 hours.
    public var shortestSeconds: Int {
        value * seconds(monthDays: 28)
    }

    /// The longest this can last, with a month as 31 days.
    public var longestSeconds: Int {
        value * seconds(monthDays: 31)
    }

    /// The date this long before `date`, by the calendar: a month before March 31 is the last day of February.
    public func before(_ date: Date, calendar: Calendar) -> Date {
        let component: Calendar.Component = switch unit {
        case .hours: .hour
        case .days: .day
        case .weeks: .weekOfYear
        case .months: .month
        }
        return calendar.date(byAdding: component, value: -value, to: date) ?? date
    }

    private func seconds(monthDays: Int) -> Int {
        switch unit {
        case .hours: 3600
        case .days: 86_400
        case .weeks: 7 * 86_400
        case .months: monthDays * 86_400
        }
    }
}

/// Reads keys either strictly (every key required and valid) or leniently over fallback values.
struct LenientReader<Key: CodingKey> {
    let container: KeyedDecodingContainer<Key>
    let lenient: Bool

    init(_ container: KeyedDecodingContainer<Key>, lenient: Bool) {
        self.container = container
        self.lenient = lenient
    }

    /// A required value: in lenient mode, a missing, mistyped or invalid one gives the fallback.
    func value<T: Decodable>(_ key: Key, else fallback: T?, where isValid: (T) -> Bool = { _ in true }) throws -> T {
        if lenient, let fallback {
            guard let value = try? container.decodeIfPresent(T.self, forKey: key), isValid(value) else { return fallback }
            return value
        }
        let value: T = try container.decode(T.self, forKey: key)
        guard isValid(value) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "invalid value")
        }
        return value
    }

    /// A value that may be null: an explicit null is kept, a missing or invalid one gives the fallback.
    func optional<T: Decodable>(_ key: Key, else fallback: T?, where isValid: (T) -> Bool = { _ in true }) throws -> T? {
        guard lenient else {
            let value: T? = try container.decodeIfPresent(T.self, forKey: key)
            if let value, !isValid(value) {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "invalid value")
            }
            return value
        }
        guard container.contains(key) else { return fallback }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        guard let value = try? container.decode(T.self, forKey: key), isValid(value) else { return fallback }
        return value
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
