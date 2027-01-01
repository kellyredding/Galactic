import AppKit
import SwiftUI

/// What a window's title bar carries besides its name: a SwiftUI view at either
/// end, a tint, and an icon before the name.
@MainActor
public enum TitleBar {
    /// `view`, to add with `addTitlebarAccessoryViewController`; those on one
    /// `edge` run inwards in the order added. With no `width` it keeps to its
    /// content's, as that changes. AppKit gives it the title bar's height.
    public static func accessory(_ view: some View, edge: HorizontalEdge,
                                 width: CGFloat? = nil) -> NSTitlebarAccessoryViewController {
        let host = width == nil ? FittingWidthHostingView(rootView: view) : NSHostingView(rootView: view)
        host.frame.size = NSSize(width: width ?? max(0, ceil(host.intrinsicContentSize.width)), height: 22)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = edge == .leading ? .leading : .trailing
        accessory.view = host
        return accessory
    }

    /// Fills `window`'s title bar, and nothing below it, with `color`; call again
    /// to change it. An `NSColor(name:dynamicProvider:)` follows the window's
    /// appearance. It does nothing to a window with no close button, and a change
    /// to a borderless style loses the tint. Not for a window whose content fills
    /// the title bar's row: the tint would cover it.
    public static func setTint(_ color: NSColor, of window: NSWindow) {
        // The window buttons' superview is the view AppKit draws the bar in.
        guard let bar = window.standardWindowButton(.closeButton)?.superview else { return }
        let tint = bar.subviews.lazy.compactMap { $0 as? TitleBarTintView }.first ?? {
            let view = TitleBarTintView(frame: bar.bounds)
            view.autoresizingMask = [.width, .height]
            bar.addSubview(view, positioned: .below, relativeTo: nil)
            // An opaque bar's own background covers the tint until the next layout.
            bar.needsLayout = true
            return view
        }()
        tint.color = color
    }

    /// Puts `image`, 16 points square, before `window`'s name; give a square one,
    /// as any other is stretched. It is copied once: call again to change it.
    /// Call it after the window has its toolbar and style, as a change of either
    /// can put AppKit's own icon back. With a toolbar, AppKit hides the icon until
    /// the pointer is near.
    ///
    /// The name then opens an empty menu on Command-click, so the window's
    /// delegate should answer `false` to `window(_:shouldPopUpDocumentPathMenu:)`
    /// and `window(_:shouldDragDocumentWith:from:with:)`. Not for a window that
    /// shows a file: the icon takes the place of its `representedURL`.
    public static func setIcon(_ image: NSImage, of window: NSWindow) {
        // AppKit draws the icon only for a window with an address, and a file's
        // would give accessibility a document.
        window.representedURL = URL(string: "window-icon:/")
        guard let button = window.standardWindowButton(.documentIconButton),
              let icon = image.copy() as? NSImage else { return }
        // A copy, so the app's own picture keeps its size.
        icon.size = NSSize(width: 16, height: 16)
        button.image = icon
        // Decoration beside the name, which AppKit would read out as a folder.
        button.cell?.setAccessibilityElement(false)
    }
}

/// Keeps its width at what its content needs. AppKit places an accessory by its
/// frame, and `fittingSize` only says that frame's width back.
final class FittingWidthHostingView<Content: View>: NSHostingView<Content> {
    override func layout() {
        super.layout()
        let width = ceil(intrinsicContentSize.width)
        // Below zero for a view with no width of its own, such as a `List`.
        guard width >= 0, abs(frame.width - width) > 0.5 else { return }
        setFrameSize(NSSize(width: width, height: frame.height))
    }
}

final class TitleBarTintView: NSView {
    var color = NSColor.clear {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }

    /// A press lands on the title bar, as it would without the tint.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
