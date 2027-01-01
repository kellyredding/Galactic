import AppKit
import ObjectiveC
import XCTest
@testable import GalacticChrome

/// The answer AppKit gets when it asks a view whether a first click may reach it.
/// Every test puts the real answers back: other tests share the process.
@MainActor
final class ClickThroughTests: XCTestCase {

    private final class RefusingView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    }

    private let plain: NSView = NSView(frame: .zero)
    private let text: NSView = NSTextView(frame: .zero)
    private let refusing: NSView = RefusingView(frame: .zero)

    private func takesTheFirstClick(_ view: NSView) -> Bool {
        view.acceptsFirstMouse(for: nil)
    }

    private func keepTheRealAnswers() {
        let selector = #selector(NSView.acceptsFirstMouse(for:))
        let types = method_getTypeEncoding(class_getInstanceMethod(NSView.self, selector)!)
        let classes: [AnyClass] = [NSView.self, NSTextView.self, RefusingView.self]
        let answers = classes.map { class_getMethodImplementation($0, selector)! }
        addTeardownBlock {
            for index in classes.indices { class_replaceMethod(classes[index], selector, answers[index], types) }
        }
    }

    override func setUpWithError() throws {
        _ = NSApplication.shared
        keepTheRealAnswers()
        XCTAssertEqual([plain, text, refusing].map(takesTheFirstClick), [false, false, false])
    }

    func testAPlainViewTakesTheFirstClickAndAClassWithItsOwnAnswerKeepsIt() {
        ClickThrough.enable()

        XCTAssertTrue(takesTheFirstClick(plain))
        XCTAssertFalse(takesTheFirstClick(text))
        XCTAssertFalse(takesTheFirstClick(refusing))
    }

    func testANamedClassTakesItThoughItAnswersForItself() {
        ClickThrough.enable(also: [NSTextView.self])
        XCTAssertTrue(takesTheFirstClick(text))
        XCTAssertFalse(takesTheFirstClick(refusing))

        ClickThrough.enable(also: [RefusingView.self])
        XCTAssertTrue(takesTheFirstClick(refusing))
    }

    func testASecondCallChangesNothing() {
        ClickThrough.enable(also: [NSTextView.self])
        ClickThrough.enable(also: [NSTextView.self])

        XCTAssertTrue(takesTheFirstClick(plain))
        XCTAssertTrue(takesTheFirstClick(text))
    }
}
