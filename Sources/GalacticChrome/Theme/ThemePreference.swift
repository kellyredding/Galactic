import Foundation

/// The light-and-dark choice: the system's, light or dark.
public enum ThemePreference: String, CaseIterable, Codable, Sendable {
    /// Follows the system's appearance.
    case system
    /// Light, whatever the system's is.
    case light
    /// Dark, whatever the system's is.
    case dark

    /// The choice in words, for a menu or a tooltip.
    public var displayName: String {
        switch self {
        case .system: return "Match system"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// The SF Symbol that stands for the choice.
    public var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    /// The choice's place in `allCases`: tag a menu item or a segment with it,
    /// so the controls that offer the choice cannot drift apart.
    public var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// The choice at `index`, or nil when there is none.
    public static func at(index: Int) -> ThemePreference? {
        allCases.indices.contains(index) ? allCases[index] : nil
    }

    /// What was saved under `key`; one that no longer reads is the system's.
    public static func load(from defaults: UserDefaults, key: String = "themePreference") -> ThemePreference {
        defaults.string(forKey: key).flatMap(ThemePreference.init(rawValue:)) ?? .system
    }

    /// Saves the choice under `key`.
    public func save(to defaults: UserDefaults, key: String = "themePreference") {
        defaults.set(rawValue, forKey: key)
    }
}
