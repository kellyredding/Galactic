import AppKit
import SwiftUI
import XCTest
@testable import GalacticChrome

/// The title bar's pieces in windows never shown, each drawn into a picture.
@MainActor
final class TitleBarTests: XCTestCase {

    private let lightTint = NSColor(srgbRed: 0.2, green: 0.8, blue: 0.6, alpha: 1)
    private let darkTint = NSColor(srgbRed: 0.5, green: 0.1, blue: 0.4, alpha: 1)

    private func window(_ title: String = "Name", _ appearance: NSAppearance.Name = .aqua,
                        style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
            styleMask: style, backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.title = title
        return window
    }

    /// The view that holds the title bar and the content.
    private func frameView(of window: NSWindow) throws -> NSView {
        try XCTUnwrap(window.contentView?.superview)
    }

    private func barHeight(of window: NSWindow) -> CGFloat {
        window.frame.height - window.contentLayoutRect.maxY
    }

    private func picture(of window: NSWindow) throws -> NSBitmapImageRep {
        let view = try frameView(of: window)
        view.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The rows of `picture` from `top`, in points from its top edge, to its foot.
    private func rows(of picture: NSBitmapImageRep, from top: CGFloat = 0) throws -> Data {
        let first = Int((top * CGFloat(picture.pixelsHigh) / picture.size.height).rounded())
        let start = try XCTUnwrap(picture.bitmapData) + first * picture.bytesPerRow
        return Data(bytes: start, count: (picture.pixelsHigh - first) * picture.bytesPerRow)
    }

    /// The color at a place in `picture`, in points from its top left. Read raw:
    /// `colorAt` misreads a picture in the display's color space.
    private func color(in picture: NSBitmapImageRep, x: CGFloat, y: CGFloat) throws -> NSColor {
        let scale = CGFloat(picture.pixelsWide) / picture.size.width
        var pixel = [Int](repeating: 0, count: 5)
        picture.getPixel(&pixel, atX: Int(x * scale), y: Int(y * scale))
        let components = pixel.prefix(4).map { CGFloat($0) / 255 }
        let color = NSColor(colorSpace: picture.colorSpace, components: components, count: 4)
        return try XCTUnwrap(color.usingColorSpace(.sRGB))
    }

    /// Near the bar's trailing end, clear of the buttons and the name.
    private func barColor(of window: NSWindow, in picture: NSBitmapImageRep) throws -> NSColor {
        try color(in: picture, x: window.frame.width - 40, y: barHeight(of: window) / 2)
    }

    private func assertBar(of window: NSWindow, is tint: NSColor, _ message: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let found = try barColor(of: window, in: picture(of: window))
        for (part, wanted) in [(found.redComponent, tint.redComponent), (found.greenComponent, tint.greenComponent),
                               (found.blueComponent, tint.blueComponent)] {
            XCTAssertEqual(part, wanted, accuracy: 0.02, message, file: file, line: line)
        }
    }

    private func views(under view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(under: $0) }
    }

    /// Runs the main loop until `done`; the limit only ends a hang.
    private func settle(_ window: NSWindow, until done: () -> Bool) {
        let limit = Date(timeIntervalSinceNow: 60)
        repeat {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            window.layoutIfNeeded()
        } while !done() && Date() < limit
    }

    // MARK: - Tint

    func testTheBarShowsItsAppearancesTintAndFailsIfMacOSMovesTheBarsViews() throws {
        let tint = NSColor(name: nil) { [lightTint, darkTint] in
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkTint : lightTint
        }
        for isTransparent in [false, true] {
            let window = window()
            window.titlebarAppearsTransparent = isTransparent
            TitleBar.setTint(tint, of: window)

            let turns = [(NSAppearance.Name.aqua, lightTint), (.darkAqua, darkTint), (.aqua, lightTint)]
            for (appearance, wanted) in turns {
                window.appearance = NSAppearance(named: appearance)
                try assertBar(of: window, is: wanted, """
                    no tint in the bar (\(appearance.rawValue), transparent \(isTransparent)): \
                    has macOS moved the title bar's views from where setTint puts its own?
                    """)
            }
        }
    }

    func testATintGivenToABarAlreadyLaidOutShowsWithNoOtherChange() throws {
        for isTransparent in [false, true] {
            let window = window()
            window.titlebarAppearsTransparent = isTransparent
            let frame = try frameView(of: window)
            frame.layoutSubtreeIfNeeded()
            var isSettled: Bool { views(under: frame).allSatisfy { !$0.needsLayout } }
            settle(window) { isSettled }
            XCTAssertTrue(isSettled)

            TitleBar.setTint(lightTint, of: window)

            try assertBar(of: window, is: lightTint, "transparent \(isTransparent)")
        }
    }

    func testAWindowWithNoCloseButtonGetsNoTintAndABorderlessStyleLosesIt() throws {
        func isTinted(_ window: NSWindow) throws -> Bool {
            views(under: try frameView(of: window)).contains { $0 is TitleBarTintView }
        }
        let unclosable = window(style: [.titled])
        TitleBar.setTint(lightTint, of: unclosable)
        XCTAssertFalse(try isTinted(unclosable))

        let window = window()
        let style = window.styleMask
        TitleBar.setTint(lightTint, of: window)
        XCTAssertTrue(try isTinted(window))
        window.styleMask = .borderless
        window.styleMask = style

        XCTAssertFalse(try isTinted(window))
    }

    func testEverythingUnderTheBarIsTheSameWithAndWithoutTheTint() throws {
        for isTransparent in [false, true] {
            let window = window()
            window.titlebarAppearsTransparent = isTransparent
            let bare = try picture(of: window)

            TitleBar.setTint(lightTint, of: window)
            let tinted = try picture(of: window)

            let bar = barHeight(of: window)
            XCTAssertNotEqual(try rows(of: tinted), try rows(of: bare), "the tint was drawn")
            XCTAssertEqual(try rows(of: tinted, from: bar), try rows(of: bare, from: bar), "\(isTransparent)")
        }
    }

    func testASecondTintChangesTheColorAndAddsNoSecondView() throws {
        let window = window()
        let frame = try frameView(of: window)
        TitleBar.setTint(lightTint, of: window)
        let first = views(under: frame)
        let tint = try XCTUnwrap(first.compactMap { $0 as? TitleBarTintView }.first)
        // An unseen window never clears `needsDisplay`, so watch for it being asked.
        var redraws = 0
        let watch = tint.observe(\.needsDisplay) { _, _ in redraws += 1 }
        defer { watch.invalidate() }

        TitleBar.setTint(darkTint, of: window)

        XCTAssertGreaterThan(redraws, 0, "a bar on screen is drawn again")
        XCTAssertEqual(views(under: frame).count, first.count)
        XCTAssertEqual(views(under: frame).filter { $0 is TitleBarTintView }.count, 1)
        try assertBar(of: window, is: darkTint, "the second color")
    }

    func testAPressOnTheBarLandsWhereItDidBeforeTheTint() throws {
        let window = window()
        let frame = try frameView(of: window)
        frame.layoutSubtreeIfNeeded()
        let points = stride(from: CGFloat(4), to: window.frame.width, by: 8).map {
            NSPoint(x: $0, y: window.frame.height - barHeight(of: window) / 2)
        }
        let before = points.map { frame.hitTest($0) }
        XCTAssertFalse(before.contains(nil))

        TitleBar.setTint(lightTint, of: window)
        frame.layoutSubtreeIfNeeded()

        for (point, view) in zip(points, before) {
            XCTAssertTrue(frame.hitTest(point) === view, "at x \(point.x)")
        }
    }

    func testTheNameIsDrawnOverTheTint() throws {
        let window = window("")
        TitleBar.setTint(lightTint, of: window)
        let unnamed = try rows(of: picture(of: window))

        window.title = "WWWWWWWW"

        XCTAssertNotEqual(try rows(of: picture(of: window)), unnamed)
    }

    func testTheTintFillsABarThatHasGrown() throws {
        let window = window()
        TitleBar.setTint(lightTint, of: window)
        try frameView(of: window).layoutSubtreeIfNeeded()

        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: window.frame.height), display: false)

        try assertBar(of: window, is: lightTint, "the far end of a wider bar")
    }

    // MARK: - Icon

    private func square(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }

    private func redPicture() -> NSImage {
        square(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    }

    /// Asked the older way: a title bar's cells give a role to no other question.
    private func accessibilityRoles(under element: Any) -> [String] {
        let role = (element as? NSObject)?
            .perform(NSSelectorFromString("accessibilityAttributeValue:"), with: NSAccessibility.Attribute.role.rawValue)?
            .takeUnretainedValue() as? String
        let children: [Any] = (element as AnyObject).accessibilityChildren?() ?? []
        return [role].compactMap { $0 } + children.flatMap { accessibilityRoles(under: $0) }
    }

    func testAnIconIsACopyBeforeTheNameThatAccessibilityIsNotTold() throws {
        let window = window("Name")
        let image = redPicture()

        TitleBar.setIcon(image, of: window)
        try frameView(of: window).layoutSubtreeIfNeeded()

        let button = try XCTUnwrap(window.standardWindowButton(.documentIconButton))
        XCTAssertEqual(button.image?.size, NSSize(width: 16, height: 16))
        XCTAssertEqual(image.size, NSSize(width: 512, height: 512))
        XCTAssertEqual(window.title, "Name")
        XCTAssertNil(window.accessibilityDocument())
        let roles = accessibilityRoles(under: window)
        XCTAssertTrue(roles.contains(NSAccessibility.Role.staticText.rawValue), "the walk reaches the name")
        XCTAssertFalse(roles.contains(NSAccessibility.Role.image.rawValue), "\(roles)")
    }

    func testAnotherCallPutsTheNewPicture() throws {
        let window = window()
        TitleBar.setIcon(redPicture(), of: window)

        TitleBar.setIcon(square(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)), of: window)

        let image = try XCTUnwrap(window.standardWindowButton(.documentIconButton)?.image)
        var place = NSRect(x: 0, y: 0, width: 16, height: 16)
        let drawn = NSBitmapImageRep(cgImage: try XCTUnwrap(
            image.cgImage(forProposedRect: &place, context: nil, hints: nil)
        ))
        // Not read raw: this picture's channels needn't be in the window's order.
        let middle = try XCTUnwrap(
            drawn.colorAt(x: drawn.pixelsWide / 2, y: drawn.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        )
        XCTAssertGreaterThan(middle.blueComponent, 0.9)
        XCTAssertLessThan(middle.redComponent, 0.1)
    }

    /// Whether the middle of the icon's place is drawn unlike the bare bar.
    private func iconIsDrawn(in window: NSWindow) throws -> Bool {
        let picture = try picture(of: window)
        let button = try XCTUnwrap(window.standardWindowButton(.documentIconButton))
        let place = button.convert(button.bounds, to: nil)
        // Gray, as this window is never in front.
        let icon = try color(in: picture, x: place.midX, y: window.frame.height - place.midY)
        let bar = try barColor(of: window, in: picture)
        return abs(icon.redComponent - bar.redComponent) > 0.1
    }

    func testTheIconStaysThroughAChangeOfTitleSubtitleAndAppearance() throws {
        let window = window()
        TitleBar.setIcon(redPicture(), of: window)
        let ours = try XCTUnwrap(window.standardWindowButton(.documentIconButton)?.image)

        let changes: [(String, () -> Void)] = [
            ("nothing yet", {}),
            ("title", { window.title = "Another name" }),
            ("subtitle", { window.subtitle = "And more" }),
            ("appearance", { window.appearance = NSAppearance(named: .darkAqua) }),
        ]
        for (name, change) in changes {
            change()

            XCTAssertTrue(try iconIsDrawn(in: window), "drawn after: \(name)")
            XCTAssertTrue(window.standardWindowButton(.documentIconButton)?.image === ours, name)
        }
    }

    // MARK: - Accessory

    private final class Words: ObservableObject {
        @Published var text = "Spent $1.00"
    }

    private struct WordsView: View {
        @ObservedObject var words: Words

        var body: some View { Text(words.text).fixedSize() }
    }

    /// Apps find a piece in the bar by its view's type, which `AnyView` would hide.
    func testAnAccessorysViewCarriesTheGivenViewsTypeWithAWidthOrWithout() {
        for width in [nil, 54] as [CGFloat?] {
            let accessory = TitleBar.accessory(WordsView(words: Words()), edge: .leading, width: width)
            let name = String(describing: type(of: accessory.view))

            XCTAssertTrue(name.contains("WordsView"), "\(name), width \(String(describing: width))")
        }
    }

    private func width(of text: String) -> CGFloat {
        let host = NSHostingView(rootView: Text(text).fixedSize())
        host.layoutSubtreeIfNeeded()
        return max(0, ceil(host.intrinsicContentSize.width))
    }

    private func place(of accessory: NSTitlebarAccessoryViewController) -> NSRect {
        accessory.view.convert(accessory.view.bounds, to: nil)
    }

    func testAnAccessoryKeepsASetWidthOrElseItsContentsAtBothEdges() throws {
        let words = Words()
        let window = window()
        func added(_ edge: HorizontalEdge, width: CGFloat? = nil) -> NSTitlebarAccessoryViewController {
            let accessory = TitleBar.accessory(WordsView(words: words), edge: edge, width: width)
            window.addTitlebarAccessoryViewController(accessory)
            return accessory
        }
        XCTAssertEqual(
            TitleBar.accessory(WordsView(words: words), edge: .leading).view.frame.width, width(of: words.text),
            "before it is in a window"
        )
        let fitted = [added(.leading), added(.trailing)]
        let set = [added(.leading, width: 54), added(.trailing, width: 54)]

        let texts = ["Spent $1.00", "Spent $1,000.00 today", "$1", "", "Spent $1.00"]
        let wanted = texts.map(width(of:))
        XCTAssertTrue(wanted[1] > wanted[0] && wanted[0] > wanted[2] && wanted[2] > 0 && wanted[3] == 0, "\(wanted)")

        for (text, width) in zip(texts, wanted) {
            words.text = text
            // Those added later on an edge stand inwards of the first.
            var isPlaced: Bool {
                fitted.allSatisfy { $0.view.frame.width == width }
                    && place(of: fitted[0]).maxX <= place(of: set[0]).minX
                    && place(of: set[1]).maxX <= place(of: fitted[1]).minX
            }
            settle(window) { isPlaced }

            XCTAssertEqual(fitted.map(\.view.frame.width), [width, width], text)
            XCTAssertEqual(set.map(\.view.frame.width), [54, 54], text)
            XCTAssertLessThanOrEqual(place(of: fitted[0]).maxX, place(of: set[0]).minX, text)
            XCTAssertLessThanOrEqual(place(of: set[1]).maxX, place(of: fitted[1]).minX, text)
            XCTAssertLessThan(place(of: set[0]).maxX, window.frame.width / 2, text)
            XCTAssertGreaterThan(place(of: set[1]).minX, window.frame.width / 2, text)
            XCTAssertEqual((fitted + set).map(\.view.frame.height),
                           Array(repeating: barHeight(of: window), count: 4), text)
            // Each later text would wait out the same limit.
            if !isPlaced { break }
        }
    }

    // MARK: - None of it

    func testAWindowGivenNoneOfItLooksAsOneDrawnBeforeAnyWasGiven() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let untouched = window("Name", appearance)
            let before = try rows(of: picture(of: untouched))

            let given = window("Name", appearance)
            given.addTitlebarAccessoryViewController(TitleBar.accessory(Text("a"), edge: .leading))
            TitleBar.setTint(lightTint, of: given)
            TitleBar.setIcon(redPicture(), of: given)

            XCTAssertNotEqual(try rows(of: picture(of: given)), before)
            XCTAssertEqual(try rows(of: picture(of: untouched)), before, "made before, \(appearance.rawValue)")
            XCTAssertEqual(
                try rows(of: picture(of: window("Name", appearance))), before, "made after, \(appearance.rawValue)"
            )
        }
    }
}
