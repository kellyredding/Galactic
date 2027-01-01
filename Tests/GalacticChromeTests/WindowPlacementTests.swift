import XCTest
@testable import GalacticChrome

/// Where a saved window opens, and how it is kept in UserDefaults.
final class WindowPlacementTests: XCTestCase {

    private let laptop = ScreenInfo(
        name: "Built-in",
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 870)
    )

    private var saved: SavedWindow {
        SavedWindow(
            frame: CGRect(x: 100, y: 100, width: 1100, height: 700),
            screenName: "Built-in",
            screenFrame: laptop.frame
        )
    }

    private let minSize = CGSize(width: 720, height: 400)

    private func screen(_ name: String, x: Double = 0, width: Double, height: Double) -> ScreenInfo {
        let frame = CGRect(x: x, y: 0, width: width, height: height)
        return ScreenInfo(
            name: name, frame: frame,
            visibleFrame: CGRect(x: x, y: 0, width: width, height: height - 30)
        )
    }

    private func place(_ window: SavedWindow, on screens: [ScreenInfo]) -> CGRect? {
        WindowPlacement.frame(for: window, on: screens, minSize: minSize)
    }

    // MARK: - Placement

    func testASavedFrameOnAConnectedScreenComesBackAsItWas() {
        XCTAssertEqual(place(saved, on: [laptop]), saved.frame)
    }

    func testItsScreenGoneItLandsInsideTheMainScreensVisibleArea() throws {
        let small = ScreenInfo(
            name: "Small",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 580)
        )

        let frame = try XCTUnwrap(place(saved, on: [small]))

        XCTAssertLessThanOrEqual(frame.maxX, 800)
        XCTAssertLessThanOrEqual(frame.maxY, 580)
        XCTAssertGreaterThanOrEqual(frame.width, 720)
    }

    func testWithNoScreensThereIsNoPlace() {
        XCTAssertNil(place(saved, on: []))
    }

    func testASavedScreenWithNoSizeIsNoPlace() {
        for screenFrame in [CGRect.zero, CGRect(x: 0, y: 0, width: -1440, height: 900)] {
            var window = saved
            window.screenFrame = screenFrame
            XCTAssertNil(place(window, on: [laptop]), "\(screenFrame)")
        }
    }

    func testOfTwoDisplaysWithOneNameItsOwnPlaceWins() {
        let left = screen("DELL", x: 1440, width: 1920, height: 1080)
        let right = screen("DELL", x: 3360, width: 1920, height: 1080)
        let window = SavedWindow(
            frame: CGRect(x: 3460, y: 100, width: 1100, height: 700),
            screenName: "DELL", screenFrame: right.frame
        )

        XCTAssertEqual(place(window, on: [laptop, left, right]), window.frame)
    }

    func testOfTwoDisplaysWithOneNameAndNeitherInItsPlaceTheFirstWins() {
        let left = screen("DELL", x: 1440, width: 1920, height: 1080)
        let right = screen("DELL", x: 3360, width: 1920, height: 1080)
        let window = SavedWindow(
            frame: CGRect(x: 5100, y: 100, width: 1100, height: 700),
            screenName: "DELL", screenFrame: CGRect(x: 5000, y: 0, width: 1920, height: 1080)
        )

        XCTAssertEqual(
            place(window, on: [laptop, left, right]),
            CGRect(x: 1540, y: 100, width: 1100, height: 700)
        )
    }

    func testAScreenThatChangedSizeScalesTheWindowsPlaceAndSize() {
        let bigger = screen("Built-in", width: 2880, height: 1800)

        XCTAssertEqual(
            place(saved, on: [bigger]),
            CGRect(x: 200, y: 200, width: 2200, height: 1400)
        )
    }

    func testAScreenThatMovedCarriesTheWindowAlong() {
        let moved = screen("Built-in", x: -1440, width: 1440, height: 900)

        XCTAssertEqual(
            place(saved, on: [screen("Other", width: 800, height: 600), moved]),
            CGRect(x: -1340, y: 100, width: 1100, height: 700)
        )
    }

    func testAWindowPartlyOffASideOrTheBottomIsBroughtInside() {
        for (origin, expected) in [
            (CGPoint(x: 900, y: 100), CGPoint(x: 340, y: 100)),
            (CGPoint(x: -300, y: 100), CGPoint(x: 0, y: 100)),
            (CGPoint(x: 100, y: -200), CGPoint(x: 100, y: 0)),
        ] {
            var window = saved
            window.frame.origin = origin
            XCTAssertEqual(place(window, on: [laptop]), CGRect(origin: expected, size: saved.frame.size), "\(origin)")
        }
    }

    func testAWindowSmallerThanTheMinimumIsGrownToIt() {
        var window = saved
        window.frame.size = CGSize(width: 300, height: 200)

        XCTAssertEqual(place(window, on: [laptop]), CGRect(x: 100, y: 100, width: 720, height: 400))
    }

    func testOnAScreenSmallerThanTheMinimumSizeItFillsTheVisibleArea() {
        let tiny = screen("Tiny", width: 640, height: 390)

        XCTAssertEqual(place(saved, on: [tiny]), tiny.visibleFrame)
    }

    // MARK: - In UserDefaults

    func testItGoesThroughUserDefaultsAsTextUnderItsThreeKeys() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.discard() }

        saved.save(to: scratch.defaults)

        XCTAssertEqual(scratch.defaults.string(forKey: "windowFrame"), "100.0 100.0 1100.0 700.0")
        XCTAssertEqual(scratch.defaults.string(forKey: "windowScreenName"), "Built-in")
        XCTAssertEqual(scratch.defaults.string(forKey: "windowScreenFrame"), "0.0 0.0 1440.0 900.0")
        XCTAssertEqual(SavedWindow.load(from: scratch.defaults), saved)
    }

    func testTextAlreadySavedUnderThoseKeysReads() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.discard() }
        scratch.defaults.set("-1340.0 12.5 1100.0 700.0", forKey: "windowFrame")
        scratch.defaults.set("DELL", forKey: "windowScreenName")
        scratch.defaults.set("-1440.0 0.0 1440.0 900.0", forKey: "windowScreenFrame")

        XCTAssertEqual(
            SavedWindow.load(from: scratch.defaults),
            SavedWindow(
                frame: CGRect(x: -1340, y: 12.5, width: 1100, height: 700),
                screenName: "DELL",
                screenFrame: CGRect(x: -1440, y: 0, width: 1440, height: 900)
            )
        )
    }

    func testNothingLoadsUnlessAllThreeRead() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.discard() }
        XCTAssertNil(SavedWindow.load(from: scratch.defaults))

        for key in ["windowFrame", "windowScreenName", "windowScreenFrame"] {
            saved.save(to: scratch.defaults)
            scratch.defaults.removeObject(forKey: key)
            XCTAssertNil(SavedWindow.load(from: scratch.defaults), "without \(key)")
        }
        for key in ["windowFrame", "windowScreenFrame"] {
            saved.save(to: scratch.defaults)
            scratch.defaults.set("1 2 3", forKey: key)
            XCTAssertNil(SavedWindow.load(from: scratch.defaults), "garbled \(key)")
        }
    }
}
