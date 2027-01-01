import AppKit
import SwiftUI

/// The chosen theme, kept in UserDefaults and applied to the whole app, so every
/// window, menu and the About panel follow, and a web page through its
/// dark-mode CSS.
@MainActor
public final class AppearanceSettings: ObservableObject {
    /// The choice in force.
    @Published public private(set) var themePreference: ThemePreference

    private let defaults: UserDefaults
    private let key: String

    /// Reads the saved choice and applies it. Needs the application to exist.
    public init(defaults: UserDefaults = .standard, key: String = "themePreference") {
        self.defaults = defaults
        self.key = key
        themePreference = ThemePreference.load(from: defaults, key: key)
        NSApp.appearance = themePreference.appearance
    }

    /// Applies and saves another choice.
    public func setThemePreference(_ theme: ThemePreference) {
        guard theme != themePreference else { return }
        themePreference = theme
        NSApp.appearance = theme.appearance
        theme.save(to: defaults, key: key)
    }
}
