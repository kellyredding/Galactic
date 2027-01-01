import AppKit
import ObjectiveC

/// Click-through: a click on a window while another app is in front brings the
/// app forward and reaches what was clicked, in one click rather than two.
///
/// `NSView` refuses that click, and SwiftUI's views can't be subclassed, so
/// `NSView`'s own answer to `acceptsFirstMouse(for:)` is replaced.
///
/// MEASURED (macOS 26.6, window not key): web and text views, a text field's
/// editor too, still say no. Name `WKWebView.self` and `NSTextView.self`.
public enum ClickThrough {
    /// Call at launch. Calling again is harmless, and adds any classes it names.
    public static func enable(also classes: [NSView.Type] = []) {
        let selector = #selector(NSView.acceptsFirstMouse(for:))
        let yes = class_getInstanceMethod(NSView.self, #selector(NSView.galacticChrome_acceptsFirstMouse(for:)))!
        // Replaces rather than exchanges: that reaches a class's own override,
        // and a second exchange would put the refusal back.
        for cls in [NSView.self] + classes {
            class_replaceMethod(cls, selector, method_getImplementation(yes), method_getTypeEncoding(yes))
        }
    }
}

private extension NSView {
    @objc func galacticChrome_acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
