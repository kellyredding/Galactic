import AppKit
import SwiftUI

/// The strip a drag resizes a sidebar by. It draws nothing: the app draws the
/// divider and gives the strip its width. `onDragEnd` also comes after a press
/// with no move, its width kept in the range, and doesn't come when the handle is
/// removed from its window in mid-drag.
public struct SidebarResizeHandle: NSViewRepresentable {
    let currentWidth: CGFloat
    let range: ClosedRange<CGFloat>
    let edge: HorizontalEdge
    let dragCursor: NSCursor
    let onDragStart: (() -> Void)?
    let onWidthChange: (CGFloat) -> Void
    let onDragEnd: (CGFloat) -> Void

    @Environment(\.isEnabled) private var isEnabled

    /// A handle for the sidebar on `edge`; `.leading` is the left in a
    /// right-to-left layout too. A drag starts from `currentWidth`, stays in
    /// `range` and shows `dragCursor`. Disable a handle whose layer is hidden but
    /// kept: a tracking area ignores opacity and hit testing, so it would still
    /// change the cursor over what is on show.
    public init(currentWidth: CGFloat, range: ClosedRange<CGFloat>, edge: HorizontalEdge = .leading,
                dragCursor: NSCursor = .resizeLeftRight, onDragStart: (() -> Void)? = nil,
                onWidthChange: @escaping (CGFloat) -> Void, onDragEnd: @escaping (CGFloat) -> Void) {
        self.currentWidth = currentWidth
        self.range = range
        self.edge = edge
        self.dragCursor = dragCursor
        self.onDragStart = onDragStart
        self.onWidthChange = onWidthChange
        self.onDragEnd = onDragEnd
    }

    /// Makes the strip's view.
    public func makeNSView(context: Context) -> NSView {
        let view = SidebarResizeHandleView(handle: self)
        view.isHidden = !isEnabled
        return view
    }

    /// Hands the view the latest values.
    public func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? SidebarResizeHandleView else { return }
        view.handle = self
        view.isHidden = !isEnabled
    }
}

final class SidebarResizeHandleView: NSView {
    var handle: SidebarResizeHandle
    // Tests neither move the real mouse nor change its cursor.
    var pointerX: () -> CGFloat = { NSEvent.mouseLocation.x }
    var setCursor: (NSCursor) -> Void = { $0.set() }

    private var drag: (x: CGFloat, width: CGFloat)?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(handle: SidebarResizeHandle) {
        self.handle = handle
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        pointerCrossed(showing: .resizeLeftRight)
    }

    override func mouseEntered(with event: NSEvent) {
        pointerCrossed(showing: .resizeLeftRight)
    }

    override func mouseExited(with event: NSEvent) {
        pointerCrossed(showing: .arrow)
    }

    override func mouseDown(with event: NSEvent) {
        guard !isHidden else { return }
        drag = (pointerX(), handle.currentWidth)
        setCursor(handle.dragCursor)
        handle.onDragStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        setCursor(handle.dragCursor)
        handle.onWidthChange(width(of: drag))
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        // Released on a handle still on show, the default cursor is right: an arrow would flicker.
        let isOver = bounds.contains(convert(event.locationInWindow, from: nil))
        if handle.dragCursor != .resizeLeftRight || !isOver || isHidden { setCursor(.arrow) }
        isHovered = isOver && !isHidden
        handle.onDragEnd(width(of: drag))
    }

    // A hidden view handles no mouseExited, so a hide puts the cursor back.
    override func viewDidHide() {
        super.viewDidHide()
        guard isHovered, drag == nil else { return }
        isHovered = false
        setCursor(.arrow)
    }

    /// A drag keeps its own cursor, and a disabled handle sets none.
    private func pointerCrossed(showing cursor: NSCursor) {
        guard !isHidden, drag == nil else { return }
        isHovered = cursor != .arrow
        setCursor(cursor)
    }

    private func width(of drag: (x: CGFloat, width: CGFloat)) -> CGFloat {
        let moved = pointerX() - drag.x
        let width = drag.width + (handle.edge == .leading ? moved : -moved)
        return min(max(width, handle.range.lowerBound), handle.range.upperBound)
    }
}
