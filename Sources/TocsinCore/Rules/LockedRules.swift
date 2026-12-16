import Foundation

/// What allowing a call with a locked rule can do: the banner shows the matching warning before it allows.
public enum ProtectionWarning: String, Codable, Sendable, CaseIterable, Comparable {
    case toolProtection = "tool-protection"
    case stopsTocsin = "stops-tocsin"
    case permanent
    case persistence

    public static func < (lhs: ProtectionWarning, rhs: ProtectionWarning) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// The simple rules built into Tocsin (`Data/locked-rules.json`): always applied whatever `rules.json` says, red,
/// never always allowed, and still blocking with protections off.
public enum LockedRules {
    /// Also given by the classifier to `kill` with Tocsin's process id.
    public static let stopTocsin: String = "locked.stop-tocsin"

    public static let simpleRules: [SimpleRule] = {
        do {
            return try JSONDecoder().decode(File.self, from: Data(EmbeddedData.lockedRulesJSON.utf8)).simpleRules
        } catch {
            preconditionFailure("Data/locked-rules.json does not load: \(error)")
        }
    }()

    /// The warning of a locked rule; tool protection is the smart rule's.
    public static func warning(for ruleID: String) -> ProtectionWarning? {
        if ruleID == SmartRuleCatalog.toolProtection { return .toolProtection }
        return simpleRules.first { $0.id == ruleID }?.warning
    }

    private struct File: Decodable {
        let simpleRules: [SimpleRule]

        enum CodingKeys: String, CodingKey {
            case simpleRules = "simple_rules"
        }
    }
}
