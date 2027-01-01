import SwiftUI
import XCTest
@testable import GalacticChrome

@MainActor
final class SidebarToggleButtonTests: XCTestCase {

    func testTheGlyphIsTheSidebarsSide() {
        XCTAssertEqual(SidebarToggleButton(isVisible: true) {}.symbolName, "sidebar.left")
        XCTAssertEqual(SidebarToggleButton(isVisible: true, edge: .leading) {}.symbolName, "sidebar.left")
        XCTAssertEqual(SidebarToggleButton(isVisible: true, edge: .trailing) {}.symbolName, "sidebar.right")
        XCTAssertEqual(SidebarToggleButton(isVisible: false, edge: .trailing) {}.symbolName, "sidebar.right")
    }

    func testWithIncreaseContrastOffTheGlyphIsDimOnlyWhileTheSidebarIsAway() {
        // A style is no Equatable; its description tells the levels apart.
        let full = "\(HierarchicalShapeStyle.primary)"
        let dim = "\(HierarchicalShapeStyle.secondary)"
        XCTAssertNotEqual(full, dim)

        XCTAssertEqual("\(SidebarToggleButton(isVisible: true) {}.ink(contrast: .standard))", full)
        XCTAssertEqual("\(SidebarToggleButton(isVisible: false) {}.ink(contrast: .standard))", dim)
    }

    func testWithIncreaseContrastOnTheGlyphTakesTheFullInkShownOrHidden() {
        let full = "\(HierarchicalShapeStyle.primary)"

        XCTAssertEqual("\(SidebarToggleButton(isVisible: true) {}.ink(contrast: .increased))", full)
        XCTAssertEqual("\(SidebarToggleButton(isVisible: false) {}.ink(contrast: .increased))", full)
    }

    /// `colorSchemeContrast` is read only, so SwiftUI's underscored key sets it.
    func testTheButtonReadsIncreaseContrastAndDrawsItsGlyphInFullBlackOrWhite() throws {
        for (scheme, full) in [(ColorScheme.light, 0.0), (.dark, 1.0)] {
            for isVisible in [true, false] {
                let button = SidebarToggleButton(isVisible: isVisible) {}
                let drawn = try picture(of: button.environment(\._colorSchemeContrast, .increased), scheme)
                let ink = try strongestInk(in: drawn)

                XCTAssertEqual(ink.alphaComponent, 1, accuracy: 0.01, "\(isVisible) \(scheme)")
                XCTAssertEqual(ink.redComponent, full, accuracy: 0.02, "\(isVisible) \(scheme)")
                XCTAssertEqual(ink.greenComponent, full, accuracy: 0.02, "\(isVisible) \(scheme)")
                XCTAssertEqual(ink.blueComponent, full, accuracy: 0.02, "\(isVisible) \(scheme)")
            }
        }
    }

    func testTheTooltipSaysWhatAPressDoesUnlessTheAppSaysOtherwise() throws {
        XCTAssertEqual(SidebarToggleButton(isVisible: true) {}.tooltip, "Hide Sidebar")
        XCTAssertEqual(SidebarToggleButton(isVisible: false) {}.tooltip, "Show Sidebar")
        XCTAssertEqual(SidebarToggleButton(isVisible: true, help: "Narrow") {}.tooltip, "Narrow")
        XCTAssertEqual(SidebarToggleButton(isVisible: false, help: "Widen") {}.tooltip, "Widen")

        let button = try XCTUnwrap(UnseenHost(SidebarToggleButton(isVisible: false) {}, for: self).buttons.first)
        XCTAssertEqual(button.accessibilityHelp?() as String?, "Show Sidebar")
    }

    func testAPressTogglesWhetherTheSidebarIsShowingOrNot() throws {
        var toggles = 0
        for isVisible in [true, false] {
            let host = UnseenHost(SidebarToggleButton(isVisible: isVisible) { toggles += 1 }, for: self)
            _ = try XCTUnwrap(host.buttons.first).accessibilityPerformPress?()
        }

        XCTAssertEqual(toggles, 2)
    }

    func testTheGlyphDrawnFollowsTheEdge() throws {
        let leading = try picture(of: SidebarToggleButton(isVisible: true) {})
        let trailing = try picture(of: SidebarToggleButton(isVisible: true, edge: .trailing) {})

        XCTAssertGreaterThan(try leading.levelsApart(from: trailing), 1)
    }

    /// Compared by halves: mirroring the layout moves the glyph by part of a pixel.
    func testTheGlyphStaysOnItsSideInARightToLeftLayout() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for edge in [HorizontalEdge.leading, .trailing] {
                let button = SidebarToggleButton(isVisible: true, edge: edge) {}
                let ink = try inkByHalf(of: button.environment(\.layoutDirection, direction))

                XCTAssertEqual(ink.left > ink.right, edge == .leading, "\(edge) \(direction)")
            }
        }
    }

    func testWithIncreaseContrastOffTheButtonIsDrawnPixelForPixelAsByHand() throws {
        for scheme in [ColorScheme.light, .dark] {
            for isVisible in [true, false] {
                for (edge, symbol) in [(HorizontalEdge.leading, "sidebar.left"), (.trailing, "sidebar.right")] {
                    let button = SidebarToggleButton(isVisible: isVisible, edge: edge) {}
                    let drawn = try picture(of: button.environment(\._colorSchemeContrast, .standard), scheme)
                    let byHand = try picture(of: ButtonByHand(isVisible: isVisible, symbolName: symbol), scheme)

                    XCTAssertLessThanOrEqual(
                        try drawn.levelsApart(from: byHand), 1, "\(isVisible) \(edge) \(scheme)"
                    )
                }
            }
        }
    }

    private func inkByHalf(of view: some View) throws -> (left: CGFloat, right: CGFloat) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        var ink: (left: CGFloat, right: CGFloat) = (0, 0)
        for x in 0..<image.pixelsWide {
            for y in 0..<image.pixelsHigh {
                let alpha = image.colorAt(x: x, y: y)?.alphaComponent ?? 0
                if x < image.pixelsWide / 2 { ink.left += alpha } else { ink.right += alpha }
            }
        }
        return ink
    }

    /// The most opaque pixel of the glyph.
    private func strongestInk(in picture: NSBitmapImageRep) throws -> NSColor {
        let colors = (0..<picture.pixelsWide).flatMap { x in
            (0..<picture.pixelsHigh).compactMap { picture.colorAt(x: x, y: $0) }
        }
        let strongest = colors.max { $0.alphaComponent < $1.alphaComponent }
        return try XCTUnwrap(strongest?.usingColorSpace(.sRGB))
    }

    private func picture(of view: some View) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
    }

    private func picture(of view: some View, _ scheme: ColorScheme) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    /// The button drawn by hand, to hold its look still.
    private struct ButtonByHand: View {
        let isVisible: Bool
        let symbolName: String

        var body: some View {
            Button {} label: {
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(isVisible ? HierarchicalShapeStyle.primary : .secondary)
                    .frame(width: 28, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
