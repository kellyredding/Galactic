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

    private func glyphs(selection: ThemePreference,
                        contrast: ColorSchemeContrast = .standard) -> [ThemeSwitcher.Glyph] {
        let switcher = ThemeSwitcher(selection: selection) { _ in }
        return ThemePreference.allCases.map { switcher.glyph(for: $0, contrast: contrast) }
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

    func testWithIncreaseContrastOnEveryGlyphTakesTheChosenInkAndTheFillStillTellsIt() {
        let full = "\(HierarchicalShapeStyle.primary)"

        for selection in ThemePreference.allCases {
            let increased = glyphs(selection: selection, contrast: .increased)
            XCTAssertEqual(increased.map { "\($0.ink)" }, [full, full, full], "\(selection)")
            XCTAssertEqual(increased.map(\.fill), glyphs(selection: selection).map(\.fill), "\(selection)")
        }
    }

    /// `colorSchemeContrast` is read only, so SwiftUI's underscored key sets it.
    func testTheSwitchReadsIncreaseContrastAndDrawsEveryGlyphInFullBlackOrWhite() throws {
        for (scheme, full) in [(ColorScheme.light, 0.0), (.dark, 1.0)] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let switcher = ThemeSwitcher(selection: .system) { _ in }
                let drawn = try picture(of: switcher.environment(\._colorSchemeContrast, contrast), scheme)
                let inks = try (0..<3).map { try strongestInk(in: drawn, segment: $0) }

                if contrast == .increased {
                    for ink in inks {
                        XCTAssertEqual(ink.alphaComponent, 1, accuracy: 0.01, "\(scheme)")
                        XCTAssertEqual(ink.redComponent, full, accuracy: 0.02, "\(scheme)")
                        XCTAssertEqual(ink.greenComponent, full, accuracy: 0.02, "\(scheme)")
                        XCTAssertEqual(ink.blueComponent, full, accuracy: 0.02, "\(scheme)")
                    }
                } else {
                    XCTAssertLessThan(inks[0].alphaComponent, 0.95, "the chosen glyph, \(scheme)")
                    XCTAssertLessThan(inks[1].alphaComponent, 0.7, "a quiet glyph, \(scheme)")
                    XCTAssertLessThan(inks[2].alphaComponent, 0.7, "a quiet glyph, \(scheme)")
                }
            }
        }
    }

    func testOnlyWithIncreaseContrastOnIsTheChosenGlyphRinged() throws {
        for selection in ThemePreference.allCases {
            let isChosen = ThemePreference.allCases.map { $0 == selection }
            XCTAssertEqual(glyphs(selection: selection).map(\.border), [.clear, .clear, .clear], "\(selection)")
            XCTAssertEqual(
                glyphs(selection: selection, contrast: .increased).map(\.border),
                isChosen.map { $0 ? Color.primary : .clear }, "\(selection)"
            )

            for scheme in [ColorScheme.light, .dark] {
                for contrast in [ColorSchemeContrast.standard, .increased] {
                    let switcher = ThemeSwitcher(selection: selection) { _ in }
                    let drawn = try picture(of: switcher.environment(\._colorSchemeContrast, contrast), scheme)
                    // Just inside each segment's leading end, clear of its glyph.
                    let ringed = try (0..<3).map { segment in
                        let x = (2 + 25 * segment) * 2 + 1
                        return try XCTUnwrap(drawn.colorAt(x: x, y: drawn.pixelsHigh / 2)).alphaComponent > 0.6
                    }

                    XCTAssertEqual(
                        ringed, isChosen.map { $0 && contrast == .increased }, "\(selection) \(scheme) \(contrast)"
                    )
                }
            }
        }
    }

    /// The most opaque pixel of a glyph's segment: 24 points wide, 1 apart, 2 in.
    private func strongestInk(in picture: NSBitmapImageRep, segment: Int) throws -> NSColor {
        let left = (2 + 25 * segment) * 2
        let colors = (left..<left + 48).flatMap { x in
            (0..<picture.pixelsHigh).compactMap { picture.colorAt(x: x, y: $0) }
        }
        let strongest = colors.max { $0.alphaComponent < $1.alphaComponent }
        return try XCTUnwrap(strongest?.usingColorSpace(.sRGB))
    }

    func testASwitchGivenNoFillIsDrawnPixelForPixelOnItsFaintPill() throws {
        for scheme in [ColorScheme.light, .dark] {
            for selection in ThemePreference.allCases {
                let plain = ThemeSwitcher(selection: selection) { _ in }
                let switcher = try picture(of: plain.environment(\._colorSchemeContrast, .standard), scheme)
                let byHand = try picture(of: SwitchByHand(selection: selection), scheme)

                XCTAssertLessThanOrEqual(try switcher.levelsApart(from: byHand), 1, "\(selection) \(scheme)")
            }
        }
    }

    func testAGivenFillIsThePillBehindTheGlyphs() throws {
        let blue = Color(.sRGB, red: 0, green: 0, blue: 1)
        for scheme in [ColorScheme.light, .dark] {
            let drawn = try picture(of: ThemeSwitcher(selection: .light, fill: blue) { _ in }, scheme)
            // A point in from the pill's leading end, outside every glyph.
            let pill = try XCTUnwrap(drawn.colorAt(x: 2, y: drawn.pixelsHigh / 2)?.usingColorSpace(.sRGB))

            XCTAssertEqual(pill.redComponent, 0, accuracy: 0.02, "\(scheme)")
            XCTAssertEqual(pill.blueComponent, 1, accuracy: 0.02, "\(scheme)")
            XCTAssertEqual(pill.alphaComponent, 1, accuracy: 0.02, "\(scheme)")
        }
    }

    private func picture(of view: some View, _ scheme: ColorScheme) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    /// The switch drawn by hand, to hold its look still.
    private struct SwitchByHand: View {
        let selection: ThemePreference

        var body: some View {
            HStack(spacing: 1) {
                ForEach(ThemePreference.allCases, id: \.self) { choice in
                    Button {} label: {
                        Image(systemName: choice.iconName)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(choice == selection ? HierarchicalShapeStyle.primary : .secondary)
                            .frame(width: 24, height: 18)
                            .background(Capsule().fill(choice == selection ? Color.primary.opacity(0.14) : .clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }
}

extension NSBitmapImageRep {
    /// The most any channel of any pixel differs from `other`'s, in levels of 255.
    /// `ImageRenderer` now and then draws one view a level apart.
    func levelsApart(from other: NSBitmapImageRep) throws -> Int {
        let shape = [pixelsWide, pixelsHigh, bitsPerSample, bitsPerPixel, Int(bitmapFormat.rawValue)]
        let otherShape = [other.pixelsWide, other.pixelsHigh, other.bitsPerSample, other.bitsPerPixel,
                          Int(other.bitmapFormat.rawValue)]
        _ = try XCTUnwrap(shape == otherShape && bitsPerSample == 8 ? true : nil, "\(shape) \(otherShape)")
        let mine = try XCTUnwrap(bitmapData)
        let theirs = try XCTUnwrap(other.bitmapData)
        var most = 0
        for row in 0..<pixelsHigh {
            for byte in 0..<pixelsWide * bitsPerPixel / 8 {
                let level = Int(mine[row * bytesPerRow + byte])
                most = max(most, abs(level - Int(theirs[row * other.bytesPerRow + byte])))
            }
        }
        return most
    }
}
