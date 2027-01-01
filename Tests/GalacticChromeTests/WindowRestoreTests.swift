import AppKit
import XCTest
@testable import GalacticChrome

/// Saving and placing a real `NSWindow`, never one on the screen.
@MainActor
final class WindowRestoreTests: XCTestCase {

    /// Says what only a window on the screen otherwise could.
    private final class StubWindow: NSWindow {
        var saysFullScreen = false
        var saysLiveResize = false

        override var styleMask: NSWindow.StyleMask {
            get { saysFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }

        override var inLiveResize: Bool { saysLiveResize }
    }

    private var screen: NSScreen!
    private var start: CGRect = .zero

    override func setUpWithError() throws {
        _ = NSApplication.shared
        screen = try XCTUnwrap(NSScreen.screens.first, "these tests need a screen")
        start = CGRect(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20, width: 400, height: 300)
    }

    private func window() -> StubWindow {
        let window = StubWindow(
            contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true
        )
        window.setFrame(start, display: false)
        return window
    }

    private func saved(_ frame: CGRect) -> SavedWindow {
        SavedWindow(frame: frame, screenName: screen.localizedName, screenFrame: screen.frame)
    }

    // MARK: - From AppKit

    func testAScreenIsReadFromAnNSScreen() {
        XCTAssertEqual(
            ScreenInfo(screen),
            ScreenInfo(name: screen.localizedName, frame: screen.frame, visibleFrame: screen.visibleFrame)
        )
    }

    func testAWindowIsSavedWithItsScreen() {
        XCTAssertEqual(SavedWindow(window()), saved(start))
    }

    func testAWindowOnNoScreenIsNotSaved() {
        let window = window()
        window.setFrameOrigin(CGPoint(x: 100_000, y: 100_000))

        XCTAssertNil(window.screen)
        XCTAssertNil(SavedWindow(window))
    }

    func testAWindowInFullScreenIsNotSaved() {
        let window = window()
        window.saysFullScreen = true

        XCTAssertNotNil(window.screen)
        XCTAssertNil(SavedWindow(window))
    }

    // MARK: - Restoring

    func testAWindowIsPutWhereItWasSaved() {
        let window = window()
        let frame = start.offsetBy(dx: 40, dy: 30)

        WindowPlacement.restore(window, to: saved(frame), minSize: CGSize(width: 100, height: 100))

        XCTAssertEqual(window.frame, frame)
        XCTAssertFalse(window.isVisible)
    }

    func testTheAppsMinimumSizeHoldsOnRestore() {
        let window = window()

        WindowPlacement.restore(window, to: saved(start), minSize: CGSize(width: 500, height: 350))

        XCTAssertEqual(window.frame.size, CGSize(width: 500, height: 350))
    }

    func testAWindowIsLeftAloneWithNothingSavedOrNoPlace() {
        let window = window()
        var nowhere = saved(start.offsetBy(dx: 40, dy: 30))
        nowhere.screenFrame = .zero

        for saved in [nil, nowhere] {
            WindowPlacement.restore(window, to: saved, minSize: CGSize(width: 500, height: 350))
            XCTAssertEqual(window.frame, start)
        }
    }

    // MARK: - When it is saved

    func testAMoveAChangeOfScreenAndAResizeByAnythingButADragSaveAtOnce() {
        let window = window()
        var saves: [SavedWindow] = []
        let watcher = SavedWindowWatcher(window: window) { saves.append($0) }

        window.setFrameOrigin(CGPoint(x: start.minX + 10, y: start.minY))
        XCTAssertEqual(saves, [saved(start.offsetBy(dx: 10, dy: 0))])

        NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: window)
        XCTAssertEqual(saves.count, 2)

        let resized = CGRect(x: start.minX + 10, y: start.minY, width: 450, height: 300)
        window.setFrame(resized, display: false)
        XCTAssertEqual(saves.count, 3)
        XCTAssertEqual(saves.last, saved(resized))
        withExtendedLifetime(watcher) {}
    }

    func testADragSavesOnceAtItsEnd() {
        let window = window()
        var saves: [SavedWindow] = []
        let watcher = SavedWindowWatcher(window: window) { saves.append($0) }

        window.saysLiveResize = true
        for step in [20.0, 40, 60] {
            window.setFrame(
                CGRect(x: start.minX + step, y: start.minY, width: 400 + step, height: 300), display: false
            )
        }
        XCTAssertEqual(saves, [])

        window.saysLiveResize = false
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        XCTAssertEqual(saves, [saved(CGRect(x: start.minX + 60, y: start.minY, width: 460, height: 300))])
        withExtendedLifetime(watcher) {}
    }

    func testTheWatcherHandsOverNothingInFullScreen() {
        let window = window()
        window.saysFullScreen = true
        var saves = 0
        let watcher = SavedWindowWatcher(window: window) { _ in saves += 1 }

        window.setFrame(start.offsetBy(dx: 10, dy: 0), display: false)

        XCTAssertEqual(saves, 0)
        withExtendedLifetime(watcher) {}
    }

    func testTheWatcherIsNotTheDelegateWatchesOneWindowAndEndsWhenReleased() {
        let window = window()
        let other = self.window()
        var saves = 0
        var watcher: SavedWindowWatcher? = SavedWindowWatcher(window: window) { _ in saves += 1 }
        weak var released: SavedWindowWatcher?
        released = watcher

        XCTAssertNil(window.delegate)
        other.setFrameOrigin(CGPoint(x: start.minX + 10, y: start.minY))
        XCTAssertEqual(saves, 0)

        watcher = nil
        XCTAssertNil(released)
        window.setFrameOrigin(CGPoint(x: start.minX + 10, y: start.minY))
        XCTAssertEqual(saves, 0)
    }

    func testTheWatcherDoesNotKeepItsWindow() {
        weak var freed: NSWindow?
        var watcher: SavedWindowWatcher?
        autoreleasepool {
            let window = self.window()
            freed = window
            watcher = SavedWindowWatcher(window: window) { _ in }
        }

        XCTAssertNil(freed)
        withExtendedLifetime(watcher) {}
    }
}
