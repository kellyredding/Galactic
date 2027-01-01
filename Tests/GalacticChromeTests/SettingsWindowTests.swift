import AppKit
import SwiftUI
import XCTest
@testable import GalacticChrome

final class SettingsWindowTests: XCTestCase {

    private let range = 0...86_400

    /// Never ordered onto the screen: it says whether it is up, and counts
    /// being brought forward.
    private final class UnseenWindow: NSWindow {
        var saysVisible = false
        var timesBroughtForward = 0

        override var isVisible: Bool { saysVisible }

        override func makeKeyAndOrderFront(_ sender: Any?) {
            timesBroughtForward += 1
            saysVisible = true
        }
    }

    private func stepped(_ text: String, placeholder: String = "", by delta: Int) -> String {
        NumberStep.stepped(text, placeholder: placeholder, by: delta, in: range)
    }

    func testAStepMovesTheTypedNumberByTheRowsStep() {
        XCTAssertEqual(stepped("60", by: 5), "65")
        XCTAssertEqual(stepped(" 60 ", by: -5), "55")
    }

    func testAnEmptyFieldStepsFromItsPlaceholderAndFromZeroWithNone() {
        XCTAssertEqual(stepped("", placeholder: "60", by: 5), "65")
        XCTAssertEqual(stepped("", by: 5), "5")
    }

    func testAStepStaysInsideTheRange() {
        XCTAssertEqual(stepped("3", by: -5), "0")
        XCTAssertEqual(stepped("86399", by: 5), "86400")
    }

    func testADecimalStepsAsADecimalAndTextStepsFromTheFloor() {
        XCTAssertEqual(stepped("0.5", by: 1), "1.5")
        XCTAssertEqual(stepped("soon", by: 1), "1")
    }

    func testANumberTooLargeForAnIntIsWrittenAsTheNumberItIs() {
        XCTAssertEqual(
            NumberStep.stepped("1e30", placeholder: "", by: 1, in: 1...Int.max),
            "9.223372036854776e+18"
        )
    }

    @MainActor
    func testTheWindowIsTitledAndClosableSizedByItsContentAndDismissedByItsCloseButton() throws {
        _ = NSApplication.shared
        var opens = 0
        var closes = 0
        let controller = SettingsWindowController(
            title: "Settings",
            content: AnyView(Color.clear.frame(width: 300, height: 120)),
            onOpen: { opens += 1 },
            onClose: { closes += 1 }
        )
        let window = try XCTUnwrap(controller.window)

        XCTAssertEqual(window.title, "Settings")
        XCTAssertEqual(window.styleMask, [.titled, .closable])
        XCTAssertTrue(window.delegate === controller)
        let hosting = try XCTUnwrap(window.contentViewController as? NSHostingController<AnyView>)
        XCTAssertEqual(hosting.sizingOptions, [.preferredContentSize])

        // The window dismisses itself, so AppKit is told not to close it.
        XCTAssertFalse(controller.windowShouldClose(window))
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(opens, 0)
        XCTAssertFalse(window.isVisible)
    }

    @MainActor
    func testAskedForAgainBeforeItOpensOrWhileItIsUpItOpensOnce() {
        _ = NSApplication.shared
        var opens = 0
        var runs = 0
        let controller = SettingsWindowController(
            title: "Settings", content: AnyView(EmptyView()), onOpen: { opens += 1 }
        )
        let window = UnseenWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        controller.window = window
        controller.runModal = { [unowned controller] _ in
            runs += 1
            if runs == 1 { controller.show() }
            // Dismissed, so the window is down as the loop returns.
            window.saysVisible = false
        }
        let pass = { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) }

        controller.show()
        controller.show()
        pass()

        XCTAssertEqual(opens, 1)
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(window.timesBroughtForward, 2, "once to open, once asked for while up")

        controller.show()
        pass()

        XCTAssertEqual(opens, 2, "it opens again once the loop has returned")
    }
}
