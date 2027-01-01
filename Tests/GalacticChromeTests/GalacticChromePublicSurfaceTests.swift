import AppKit
import SwiftUI
import XCTest
import GalacticChrome

/// Every public piece, made as an app makes it: a plain import, so anything an
/// app cannot reach fails to compile here.
final class GalacticChromePublicSurfaceTests: XCTestCase {

    @MainActor
    func testTheSettingsCardsAreBuiltFromOutside() {
        // Chrome a host can build its own rows from.
        XCTAssertNotNil(SettingsCard(title: "Index") { EmptyView() })
        XCTAssertNotNil(SettingsRow(label: "Root") { EmptyView() })
    }

    @MainActor
    func testTheThemeChoiceIsReachedFromOutside() throws {
        _ = NSApplication.shared
        let before = NSApp.appearance
        defer { NSApp.appearance = before }
        let scratch = try ScratchDefaults()
        defer { scratch.discard() }

        let theme = ThemePreference.load(from: scratch.defaults, key: "theme")
        theme.save(to: scratch.defaults)
        XCTAssertEqual(ThemePreference.at(index: theme.index), theme)
        XCTAssertFalse(theme.displayName.isEmpty)
        XCTAssertFalse(theme.iconName.isEmpty)
        XCTAssertNil(theme.appearance)

        let settings = AppearanceSettings(defaults: scratch.defaults, key: "theme")
        settings.setThemePreference(.light)
        XCTAssertEqual(settings.themePreference, .light)
    }

    @MainActor
    func testTheSettingsWindowsPiecesAreMadeFromOutside() {
        _ = NSApplication.shared
        let tab = SettingsTabItem(id: "general", title: "General", icon: "gear")
        XCTAssertEqual([tab.id, tab.title, tab.icon], ["general", "General", "gear"])
        XCTAssertNotNil(SettingsTabStrip(tabs: [tab], selection: tab.id) { _ in })
        XCTAssertNotNil(SettingsTabStrip(tabs: [tab], selection: tab.id, tabWidth: 92) { _ in })
        XCTAssertNotNil(SettingsTabButton(title: "General", icon: "gear", isSelected: true) {})

        let text = Binding.constant("")
        XCTAssertNotNil(SettingsNumberRow(
            label: "Interval", text: text, placeholder: "60", unit: "seconds", step: 5, range: 0...90, commit: {}
        ))
        XCTAssertNotNil(SettingsNumberRow(
            label: "Interval", text: text, placeholder: "60", unit: "seconds", step: 5, range: 0...90, commit: {},
            trailing: { Text("Default") }
        ))
        XCTAssertEqual(NumberStep.stepped("", placeholder: "60", by: 5, in: 0...90), "65")

        let controller = SettingsWindowController(title: "Settings", content: AnyView(EmptyView()))
        XCTAssertNotNil(controller.window)
        XCTAssertNotNil(SettingsWindowController(
            title: "Settings", content: AnyView(EmptyView()), onOpen: {}, onClose: {}
        ))
        // Named, not called: it would put a window on the screen.
        let show: () -> Void = controller.show
        XCTAssertNotNil(show)
    }

    @MainActor
    func testTheHistoryArrowsAreMadeFromOutside() {
        var back = HistoryArrow(title: "Back", shortcut: "⌘[", isEnabled: false)
        back.isEnabled = true
        XCTAssertEqual([back.title, back.shortcut], ["Back", "⌘["])
        XCTAssertNotEqual(back, HistoryArrow(title: "Forward", shortcut: "⌘]", isEnabled: true))
        XCTAssertNotNil(HistoryArrowButtons(back: back, forward: back, onBack: {}, onForward: {}))
    }

    @MainActor
    func testTheSidebarsPiecesAreMadeFromOutside() {
        XCTAssertNotNil(SidebarToggleButton(isVisible: true) {})
        XCTAssertNotNil(SidebarToggleButton(isVisible: false, edge: .trailing, help: "Hide List") {})

        XCTAssertNotNil(SidebarResizeHandle(
            currentWidth: 240, range: 180...400, onWidthChange: { _ in }, onDragEnd: { _ in }
        ))
        XCTAssertNotNil(SidebarResizeHandle(
            currentWidth: 240, range: 180...400, edge: .trailing, dragCursor: .closedHand,
            onDragStart: {}, onWidthChange: { _ in }, onDragEnd: { _ in }
        ))
        // The view behind the handle stays the library's own.
        XCTAssertTrue(SidebarResizeHandle.NSViewType.self == NSView.self)
    }

    @MainActor
    func testTheThemeSwitcherIsMadeFromOutside() {
        XCTAssertNotNil(ThemeSwitcher(selection: .system) { _ in })
        XCTAssertNotNil(ThemeSwitcher(selection: .system, fill: .clear) { _ in })
    }

    @MainActor
    func testTheTitleBarsPiecesAreReachedFromOutside() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false

        window.addTitlebarAccessoryViewController(TitleBar.accessory(EmptyView(), edge: .leading))
        XCTAssertEqual(TitleBar.accessory(EmptyView(), edge: .trailing, width: 54).view.frame.width, 54)
        let bar = try XCTUnwrap(window.standardWindowButton(.closeButton)?.superview)
        let untinted = bar.subviews.count
        TitleBar.setTint(.systemTeal, of: window)
        XCTAssertEqual(bar.subviews.count, untinted + 1)
        TitleBar.setIcon(NSImage(size: NSSize(width: 16, height: 16)), of: window)

        XCTAssertEqual(window.titlebarAccessoryViewControllers.count, 1)
    }

    func testClickThroughIsReachedFromOutside() {
        // Named, not called: it would change every view in the test process.
        // Compared as types: a function taking any class would convert to this one.
        let enable = ClickThrough.enable(also:)
        XCTAssertTrue(type(of: enable) == (([NSView.Type]) -> Void).self)
        let enableForViewsAlone: () -> Void = { ClickThrough.enable() }
        XCTAssertNotNil(enableForViewsAlone)
    }

    @MainActor
    func testTheWindowPlacementPiecesAreMadeFromOutside() throws {
        _ = NSApplication.shared
        let scratch = try ScratchDefaults()
        defer { scratch.discard() }
        var saved = SavedWindow(frame: .zero, screenName: "", screenFrame: .zero)
        saved.frame = CGRect(x: 10, y: 10, width: 800, height: 600)
        saved.screenName = "Built-in"
        saved.screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        saved.save(to: scratch.defaults)
        XCTAssertEqual(SavedWindow.load(from: scratch.defaults), saved)

        let window = NSWindow()
        _ = SavedWindow(window)
        WindowPlacement.restore(window, to: nil, minSize: window.minSize)
        XCTAssertNotNil(SavedWindowWatcher(window: window) { _ in })
    }
}
