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
