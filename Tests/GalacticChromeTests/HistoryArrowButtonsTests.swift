import SwiftUI
import XCTest
@testable import GalacticChrome

@MainActor
final class HistoryArrowButtonsTests: XCTestCase {

    private var presses: [String] = []

    private func host(back: Bool = true, forward: Bool = true) -> UnseenHost {
        UnseenHost(HistoryArrowButtons(
            back: HistoryArrow(title: "Back", shortcut: "⌘[", isEnabled: back),
            forward: HistoryArrow(title: "Forward", shortcut: "⌘]", isEnabled: forward),
            onBack: { [unowned self] in presses.append("back") },
            onForward: { [unowned self] in presses.append("forward") }
        ), for: self)
    }

    func testEachArrowsPressRunsItsOwnAction() throws {
        let host = host()

        _ = try XCTUnwrap(host.button("Back")).accessibilityPerformPress?()
        XCTAssertEqual(presses, ["back"])

        _ = try XCTUnwrap(host.button("Forward")).accessibilityPerformPress?()
        XCTAssertEqual(presses, ["back", "forward"])
    }

    func testADisabledArrowTakesNoPress() throws {
        let host = host(back: false)
        let back = try XCTUnwrap(host.button("Back"))

        XCTAssertEqual(back.isAccessibilityEnabled?(), false)
        _ = back.accessibilityPerformPress?()
        XCTAssertEqual(presses, [])
    }

    func testAnArrowsTooltipNamesItAndItsKeys() throws {
        let back = try XCTUnwrap(host().button("Back"))

        XCTAssertEqual(back.accessibilityHelp?() as String?, "Back (⌘[)")
    }

    private func buttons(back: Bool, forward: Bool) -> HistoryArrowButtons {
        HistoryArrowButtons(
            back: HistoryArrow(title: "Back", shortcut: "⌘[", isEnabled: back),
            forward: HistoryArrow(title: "Forward", shortcut: "⌘]", isEnabled: forward),
            onBack: {}, onForward: {}
        )
    }

    func testEachArrowDrawsItsOwnChevron() {
        let buttons = buttons(back: true, forward: true)

        XCTAssertEqual([buttons.backGlyph.arrow.title, buttons.forwardGlyph.arrow.title], ["Back", "Forward"])
        XCTAssertEqual(buttons.backGlyph.symbolName, "chevron.backward")
        XCTAssertEqual(buttons.forwardGlyph.symbolName, "chevron.forward")
    }

    func testOnlyADisabledArrowIsDim() {
        // A style is no Equatable; its description tells the levels apart.
        let full = "\(HierarchicalShapeStyle.primary)"
        let dim = "\(HierarchicalShapeStyle.tertiary)"
        XCTAssertNotEqual(full, dim)

        for (back, forward) in [(true, false), (false, true)] {
            let buttons = buttons(back: back, forward: forward)

            XCTAssertEqual("\(buttons.backGlyph.ink)", back ? full : dim)
            XCTAssertEqual("\(buttons.forwardGlyph.ink)", forward ? full : dim)
        }
    }
}
