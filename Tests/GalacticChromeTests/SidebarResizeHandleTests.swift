import AppKit
import SwiftUI
import XCTest
@testable import GalacticChrome

/// The handle's drag and cursors, with the pointer and the cursor both stood in
/// for: nothing here moves the real mouse or changes what it looks like.
@MainActor
final class SidebarResizeHandleTests: XCTestCase {

    private var pointer: CGFloat = 0
    private var cursors: [NSCursor] = []
    private var starts = 0
    private var changes: [CGFloat] = []
    private var ends: [CGFloat] = []

    private let onTheHandle = CGPoint(x: 4, y: 50)
    private let offTheHandle = CGPoint(x: 300, y: 50)

    private func handle(width: CGFloat = 240, edge: HorizontalEdge = .leading,
                        dragCursor: NSCursor = .resizeLeftRight) -> SidebarResizeHandle {
        SidebarResizeHandle(
            currentWidth: width, range: 180...400, edge: edge, dragCursor: dragCursor,
            onDragStart: { [unowned self] in starts += 1 },
            onWidthChange: { [unowned self] in changes.append($0) },
            onDragEnd: { [unowned self] in ends.append($0) }
        )
    }

    private func standIn(for view: SidebarResizeHandleView) {
        view.pointerX = { [unowned self] in pointer }
        view.setCursor = { [unowned self] in cursors.append($0) }
    }

    private func view(edge: HorizontalEdge = .leading,
                      dragCursor: NSCursor = .resizeLeftRight) -> SidebarResizeHandleView {
        let view = SidebarResizeHandleView(handle: handle(edge: edge, dragCursor: dragCursor))
        view.frame = NSRect(x: 0, y: 0, width: 8, height: 100)
        standIn(for: view)
        return view
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func crossing(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(
            with: type, location: onTheHandle, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        )!
    }

    private func press(_ view: NSView, at x: CGFloat) {
        pointer = x
        view.mouseDown(with: mouse(.leftMouseDown, at: onTheHandle))
    }

    private func drag(_ view: NSView, to x: CGFloat) {
        pointer = x
        view.mouseDragged(with: mouse(.leftMouseDragged, at: onTheHandle))
    }

    private func release(_ view: NSView, at x: CGFloat, over point: CGPoint? = nil) {
        pointer = x
        view.mouseUp(with: mouse(.leftMouseUp, at: point ?? onTheHandle))
    }

    private func hover(_ view: NSView) {
        view.mouseEntered(with: crossing(.mouseEntered))
        view.cursorUpdate(with: crossing(.cursorUpdate))
        view.mouseExited(with: crossing(.mouseExited))
    }

    // MARK: - Widths

    func testOnTheLeadingEdgeADragRightWidensTheSidebar() {
        let view = view()

        press(view, at: 500)
        drag(view, to: 560)
        drag(view, to: 470)
        release(view, at: 530)

        XCTAssertEqual(changes, [300, 210])
        XCTAssertEqual(ends, [270])
    }

    func testOnTheTrailingEdgeADragLeftWidensTheSidebar() {
        let view = view(edge: .trailing)

        press(view, at: 500)
        drag(view, to: 440)
        drag(view, to: 530)
        release(view, at: 470)

        XCTAssertEqual(changes, [300, 210])
        XCTAssertEqual(ends, [270])
    }

    func testTheWidthStopsAtBothEndsOfTheRangeOnEitherEdge() {
        for (edge, wider) in [(HorizontalEdge.leading, 1000.0), (.trailing, -1000.0)] {
            changes = []
            ends = []
            let view = view(edge: edge)

            press(view, at: 500)
            drag(view, to: 500 + wider)
            drag(view, to: 500 - wider)
            release(view, at: 500 + wider)

            XCTAssertEqual(changes, [400, 180], "\(edge)")
            XCTAssertEqual(ends, [400], "\(edge)")
        }
    }

    // MARK: - What starts and ends a drag

    func testOnlyAPressStartsADragAndOnlyItsReleaseEndsIt() {
        let view = view()

        drag(view, to: 40)
        release(view, at: 40)
        XCTAssertEqual([starts, changes.count, ends.count], [0, 0, 0])

        press(view, at: 500)
        XCTAssertEqual([starts, changes.count, ends.count], [1, 0, 0])

        release(view, at: 500)
        XCTAssertEqual(ends, [240])

        drag(view, to: 560)
        release(view, at: 560)
        XCTAssertEqual([starts, changes.count, ends.count], [1, 0, 1])
    }

    func testAHandleWithNoStartActionStillDrags() {
        let view = view()
        view.handle = SidebarResizeHandle(
            currentWidth: 240, range: 180...400,
            onWidthChange: { [unowned self] in changes.append($0) },
            onDragEnd: { [unowned self] in ends.append($0) }
        )

        press(view, at: 500)
        drag(view, to: 510)
        release(view, at: 510)

        XCTAssertEqual(changes, [250])
        XCTAssertEqual(ends, [250])
    }

    // MARK: - Cursors

    func testAPointerOverTheHandleShowsTheResizeCursorAndLeavingItTheArrow() {
        hover(view(dragCursor: .closedHand))

        XCTAssertEqual(cursors, [.resizeLeftRight, .resizeLeftRight, .arrow])
    }

    func testTheHandleAsksForTheEventsItsCursorsComeFrom() throws {
        let view = view()

        view.updateTrackingAreas()
        view.updateTrackingAreas()

        XCTAssertEqual(view.trackingAreas.count, 1)
        let area = try XCTUnwrap(view.trackingAreas.first)
        XCTAssertEqual(area.options, [.mouseEnteredAndExited, .activeInActiveApp, .cursorUpdate])
        XCTAssertTrue(area.owner === view)
    }

    func testByDefaultADragKeepsTheResizeCursorAndSetsNoOther() {
        let view = view()

        press(view, at: 500)
        drag(view, to: 520)
        release(view, at: 520)

        XCTAssertEqual(cursors, [.resizeLeftRight, .resizeLeftRight])
    }

    func testAReleaseOffTheHandlePutsTheArrowBack() {
        let view = view()

        press(view, at: 500)
        release(view, at: 900, over: offTheHandle)

        XCTAssertEqual(cursors, [.resizeLeftRight, .arrow])
    }

    func testTheReleaseIsJudgedWhereTheHandleIsInItsWindow() {
        let view = view()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        view.frame.origin.x = 100
        content.addSubview(view)

        press(view, at: 500)
        release(view, at: 500, over: CGPoint(x: 104, y: 50))
        XCTAssertEqual(cursors, [.resizeLeftRight])

        press(view, at: 500)
        release(view, at: 500, over: onTheHandle)
        XCTAssertEqual(cursors, [.resizeLeftRight, .resizeLeftRight, .arrow])
    }

    func testAnotherDragCursorShowsThroughTheDragAndIsPutBackAtItsEnd() {
        for point in [onTheHandle, offTheHandle] {
            cursors = []
            let view = view(dragCursor: .closedHand)

            press(view, at: 500)
            drag(view, to: 520)
            release(view, at: 520, over: point)

            XCTAssertEqual(cursors, [.closedHand, .closedHand, .arrow])
        }
    }

    func testAPointerCrossingTheHandleMidDragChangesNothing() {
        let view = view(dragCursor: .closedHand)

        press(view, at: 500)
        cursors = []
        hover(view)

        XCTAssertEqual(cursors, [])
    }

    // MARK: - Disabled

    func testADisabledHandleSetsNoCursorAndStartsNoDrag() throws {
        let host = UnseenHost(handle().disabled(true), for: self)
        let view = try XCTUnwrap(host.view(SidebarResizeHandleView.self))
        standIn(for: view)

        hover(view)
        press(view, at: 500)
        drag(view, to: 560)
        release(view, at: 560, over: offTheHandle)

        XCTAssertEqual(cursors, [])
        XCTAssertEqual([starts, changes.count, ends.count], [0, 0, 0])
    }

    func testAHandleFollowsItsViewBeingDisabledAndItsWidthChanging() throws {
        let host = UnseenHost(handle().disabled(false), for: self)
        let view = try XCTUnwrap(host.view(SidebarResizeHandleView.self))
        standIn(for: view)

        host.show(handle().disabled(true))
        hover(view)
        XCTAssertEqual(cursors, [])

        host.show(handle(width: 300).disabled(false))
        press(view, at: 500)
        release(view, at: 520)
        XCTAssertEqual(ends, [320])
    }

    func testDisablingAHandleUnderThePointerPutsTheArrowBack() throws {
        let host = UnseenHost(handle().disabled(false), for: self)
        let view = try XCTUnwrap(host.view(SidebarResizeHandleView.self))
        standIn(for: view)

        view.mouseEntered(with: crossing(.mouseEntered))
        host.show(handle().disabled(true))

        XCTAssertEqual(cursors, [.resizeLeftRight, .arrow])
    }

    func testAHandleDisabledMidDragAndReleasedOnItselfPutsTheArrowBack() {
        let view = view()

        press(view, at: 500)
        view.isHidden = true
        XCTAssertEqual(cursors, [.resizeLeftRight])
        release(view, at: 500)

        XCTAssertEqual(cursors, [.resizeLeftRight, .arrow])
        XCTAssertEqual(ends, [240])
    }

    func testHidingAHandleThePointerIsNotOnSetsNoCursor() {
        let untouched = view()
        untouched.isHidden = true
        XCTAssertEqual(cursors, [])

        let left = view()
        hover(left)
        cursors = []
        left.isHidden = true
        XCTAssertEqual(cursors, [])
    }

    func testADragThatEndsOffTheHandleLeavesNothingForAHideToPutBack() {
        let view = view()

        view.mouseEntered(with: crossing(.mouseEntered))
        press(view, at: 500)
        release(view, at: 900, over: offTheHandle)
        cursors = []
        view.isHidden = true

        XCTAssertEqual(cursors, [])
    }

    func testADragThatEndsOnTheHandleLeavesACursorAHidePutsBack() {
        let view = view()

        press(view, at: 500)
        release(view, at: 500)
        cursors = []
        view.isHidden = true

        XCTAssertEqual(cursors, [.arrow])
    }

    // MARK: - The end of a drag

    func testAPressWithNoMoveEndsWithItsWidthKeptInTheRange() {
        let view = view()
        view.handle = handle(width: 500)

        press(view, at: 500)
        release(view, at: 500)

        XCTAssertEqual(changes, [])
        XCTAssertEqual(ends, [400])
    }

    /// AppKit sends a removed view no release, so the removal must not end the drag either.
    func testRemovingAHandleMidDragEndsNoDrag() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let view = view()
        window.contentView?.addSubview(view)

        press(view, at: 500)
        drag(view, to: 560)
        view.removeFromSuperview()

        XCTAssertEqual(ends, [])
    }

    // MARK: - Direction

    func testTheLeadingEdgeIsTheLeftInARightToLeftLayoutToo() throws {
        let host = UnseenHost(handle().environment(\.layoutDirection, .rightToLeft), for: self)
        let view = try XCTUnwrap(host.view(SidebarResizeHandleView.self))
        standIn(for: view)

        press(view, at: 500)
        drag(view, to: 560)

        XCTAssertEqual(changes, [300])
    }
}
