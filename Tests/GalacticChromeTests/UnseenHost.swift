import AppKit
import SwiftUI
import XCTest

/// A SwiftUI view in a window that is never ordered onto the screen, and what
/// accessibility finds in it, so a button is pressed without a real click.
@MainActor
struct UnseenHost {
    private let window: NSWindow
    private let hosting: NSHostingView<AnyView>

    // SwiftUI builds its accessibility tree only for an assistive client, so the
    // test says it is one. Sent by name: Swift's spelling is deprecated.
    static var isAssistiveClient: Bool {
        get {
            let value = NSApplication.shared.perform(
                NSSelectorFromString("accessibilityAttributeValue:"), with: "AXEnhancedUserInterface"
            )
            return value?.takeUnretainedValue() as? Bool ?? false
        }
        set {
            NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: newValue, with: "AXEnhancedUserInterface"
            )
        }
    }

    init(_ view: some View, for test: XCTestCase) {
        let before = Self.isAssistiveClient
        test.addTeardownBlock { @MainActor in Self.isAssistiveClient = before }
        Self.isAssistiveClient = true
        hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    func show(_ view: some View) {
        hosting.rootView = AnyView(view)
        hosting.layoutSubtreeIfNeeded()
    }

    var buttons: [AnyObject] {
        elements(under: hosting).filter { $0.accessibilityRole?() == .button }
    }

    func button(_ label: String) -> AnyObject? {
        buttons.first { ($0.accessibilityLabel?() as String?) == label }
    }

    func view<T: NSView>(_ type: T.Type) -> T? {
        func find(in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap(find).first
        }
        return find(in: hosting)
    }

    private func elements(under element: Any) -> [AnyObject] {
        let object = element as AnyObject
        let children: [Any] = object.accessibilityChildren?() ?? []
        return [object] + children.flatMap { elements(under: $0) }
    }
}

/// What the host changes for the whole process, a test gets back.
@MainActor
final class UnseenHostTests: XCTestCase {

    func testAHostPutsBackThatNoAssistiveClientWasThereWhenTheTestEnds() {
        endsAsItStarted(false)
    }

    func testAHostLeavesAnAssistiveClientThatWasAlreadyThere() {
        endsAsItStarted(true)
    }

    /// Teardown blocks run last first, so these two see what the host's has done.
    private func endsAsItStarted(_ start: Bool) {
        let found = UnseenHost.isAssistiveClient
        addTeardownBlock { @MainActor in UnseenHost.isAssistiveClient = found }
        UnseenHost.isAssistiveClient = start
        addTeardownBlock { @MainActor in XCTAssertEqual(UnseenHost.isAssistiveClient, start) }

        _ = UnseenHost(EmptyView(), for: self)

        XCTAssertTrue(UnseenHost.isAssistiveClient)
    }
}
