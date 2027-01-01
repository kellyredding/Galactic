import SwiftUI
import XCTest
@testable import GalacticChrome

@MainActor
final class ThemeSwitcherTests: XCTestCase {

    func testAPressChoosesThatGlyphsThemeTheChosenOneIncluded() throws {
        var chosen: [ThemePreference] = []
        let host = UnseenHost(ThemeSwitcher(selection: .light) { chosen.append($0) }, for: self)

        for choice in ThemePreference.allCases {
            _ = try XCTUnwrap(host.button(choice.displayName)).accessibilityPerformPress?()
        }

        XCTAssertEqual(chosen, [.system, .light, .dark])
    }

    func testOnlyTheChosenGlyphIsSelected() throws {
        let host = UnseenHost(ThemeSwitcher(selection: .dark) { _ in }, for: self)

        let selected = try ThemePreference.allCases.map {
            try XCTUnwrap(host.button($0.displayName)).isAccessibilitySelected?()
        }

        XCTAssertEqual(selected, [false, false, true])
    }

    private func glyphs(selection: ThemePreference) -> [ThemeSwitcher.Glyph] {
        let switcher = ThemeSwitcher(selection: selection) { _ in }
        return ThemePreference.allCases.map(switcher.glyph(for:))
    }

    func testEachThemeDrawsItsOwnGlyph() {
        XCTAssertEqual(
            glyphs(selection: .system).map(\.symbolName),
            ["circle.lefthalf.filled", "sun.max.fill", "moon.fill"]
        )
    }

    func testOnlyTheGlyphsNotChosenAreDim() {
        // A style is no Equatable; its description tells the levels apart.
        let full = "\(HierarchicalShapeStyle.primary)"
        let dim = "\(HierarchicalShapeStyle.secondary)"
        XCTAssertNotEqual(full, dim)

        for selection in ThemePreference.allCases {
            XCTAssertEqual(
                glyphs(selection: selection).map { "\($0.ink)" },
                ThemePreference.allCases.map { $0 == selection ? full : dim }, "\(selection)"
            )
        }
    }

    func testOnlyTheChosenGlyphIsFilled() {
        for selection in ThemePreference.allCases {
            XCTAssertEqual(
                glyphs(selection: selection).map(\.fill),
                ThemePreference.allCases.map { $0 == selection ? Color.primary.opacity(0.14) : .clear },
                "\(selection)"
            )
        }
    }
}
