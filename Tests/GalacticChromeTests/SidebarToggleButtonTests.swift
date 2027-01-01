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

    func testTheGlyphIsDimOnlyWhileTheSidebarIsAway() {
        // A style is no Equatable; its description tells the levels apart.
        let full = "\(HierarchicalShapeStyle.primary)"
        let dim = "\(HierarchicalShapeStyle.secondary)"
        XCTAssertNotEqual(full, dim)

        XCTAssertEqual("\(SidebarToggleButton(isVisible: true) {}.ink)", full)
        XCTAssertEqual("\(SidebarToggleButton(isVisible: false) {}.ink)", dim)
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

        XCTAssertNotEqual(leading, trailing)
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

    private func picture(of view: some View) throws -> Data {
        let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
        return try XCTUnwrap(image.dataProvider?.data) as Data
    }
}
