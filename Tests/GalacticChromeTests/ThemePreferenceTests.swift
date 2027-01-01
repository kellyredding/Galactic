import AppKit
import XCTest
@testable import GalacticChrome

final class ThemePreferenceTests: XCTestCase {

    private var scratch: ScratchDefaults!
    private var suite: UserDefaults { scratch.defaults }

    override func setUpWithError() throws {
        scratch = try ScratchDefaults()
    }

    override func tearDown() {
        scratch.discard()
    }

    func testTheChoicesRunSystemLightDarkEachFindableByItsIndex() {
        XCTAssertEqual(ThemePreference.allCases, [.system, .light, .dark])
        XCTAssertEqual(ThemePreference.at(index: 2), .dark)
        XCTAssertNil(ThemePreference.at(index: 3))
        XCTAssertEqual(ThemePreference.dark.index, 2)
    }

    func testWithNoThemeSavedItMatchesTheSystem() {
        XCTAssertEqual(ThemePreference.load(from: suite), .system)
    }

    func testASavedThemeIsReadBack() {
        ThemePreference.dark.save(to: suite)
        XCTAssertEqual(ThemePreference.load(from: suite), .dark)
    }

    func testAThemeThatNoLongerReadsIsTheSystems() {
        ThemePreference.dark.save(to: suite)
        suite.set("sepia", forKey: "themePreference")
        XCTAssertEqual(ThemePreference.load(from: suite), .system)
    }

    func testTheThemeIsSavedUnderThemePreferenceUnlessAnotherKeyIsGiven() {
        ThemePreference.light.save(to: suite)
        ThemePreference.dark.save(to: suite, key: "other")

        XCTAssertEqual(suite.string(forKey: "themePreference"), "light")
        XCTAssertEqual(suite.string(forKey: "other"), "dark")
        XCTAssertEqual(ThemePreference.load(from: suite, key: "other"), .dark)
        XCTAssertEqual(ThemePreference.load(from: suite), .light)
    }

    func testAnAppsOwnSettingsKeepTheChoiceByItsRawValue() throws {
        struct Settings: Codable, Equatable {
            var theme: ThemePreference
        }

        for theme in ThemePreference.allCases {
            let written = try JSONEncoder().encode(Settings(theme: theme))
            XCTAssertEqual(String(decoding: written, as: UTF8.self), "{\"theme\":\"\(theme.rawValue)\"}")
        }
        let read = try JSONDecoder().decode(Settings.self, from: Data("{\"theme\":\"dark\"}".utf8))
        XCTAssertEqual(read, Settings(theme: .dark))
    }

    func testEachChoiceHasItsWordsSymbolAndAppearance() {
        XCTAssertEqual(ThemePreference.allCases.map(\.displayName), ["Match system", "Light", "Dark"])
        XCTAssertEqual(ThemePreference.allCases.map(\.iconName),
                       ["circle.lefthalf.filled", "sun.max.fill", "moon.fill"])
        XCTAssertNil(ThemePreference.system.appearance)
        XCTAssertEqual(ThemePreference.light.appearance?.name, .aqua)
        XCTAssertEqual(ThemePreference.dark.appearance?.name, .darkAqua)
    }

    @MainActor
    func testTheSavedThemeIsAppliedAtTheStartAndANewOneIsAppliedAndSaved() {
        _ = NSApplication.shared
        let before = NSApp.appearance
        defer { NSApp.appearance = before }
        ThemePreference.dark.save(to: suite, key: "other")

        let settings = AppearanceSettings(defaults: suite, key: "other")
        XCTAssertEqual(settings.themePreference, .dark)
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)

        settings.setThemePreference(.light)
        XCTAssertEqual(settings.themePreference, .light)
        XCTAssertEqual(NSApp.appearance?.name, .aqua)
        XCTAssertEqual(suite.string(forKey: "other"), "light")
        XCTAssertNil(suite.string(forKey: "themePreference"))

        settings.setThemePreference(.system)
        XCTAssertNil(NSApp.appearance)
    }

    @MainActor
    func testChoosingTheThemeAlreadyInForceSavesNothing() {
        _ = NSApplication.shared
        let before = NSApp.appearance
        defer { NSApp.appearance = before }

        let settings = AppearanceSettings(defaults: suite)
        settings.setThemePreference(.system)

        XCTAssertNil(suite.string(forKey: "themePreference"))
    }
}
