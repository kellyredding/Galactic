import AppKit
import SwiftUI
import XCTest

@testable import Galactic

/// ⌥↩ sent to the real view while the query field has the caret. A text field
/// reads that chord as "insert a newline", so only the key itself can show
/// that the panel gets it first.
///
/// The window is never ordered in, and the events are handed to it directly.
@MainActor
final class FileSearchOptionReturnTests: XCTestCase {

    private var dir: URL!
    private var home: URL!
    private var window: NSWindow!
    private var presenter: FileSearchPresenter!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-option-return-\(UUID().uuidString)")
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("search-option-home-\(UUID().uuidString)")
        setenv("GALACTIC_HOME", home.path, 1)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("alpha"),
            withIntermediateDirectories: true
        )
        try Data("needle\n".utf8)
            .write(to: dir.appendingPathComponent("alpha/one.rb"))
        try Data("needle\n".utf8).write(to: dir.appendingPathComponent("top.rb"))
    }

    override func tearDown() async throws {
        presenter?.dismiss()
        window?.contentView = nil
        window = nil
        presenter = nil
        unsetenv("GALACTIC_HOME")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: home)
        try await super.tearDown()
    }

    func testOptionReturnSearchesDeeperAndLeavesTheQueryAlone() async throws {
        let presenter = FileSearchPresenter()
        self.presenter = presenter
        presenter.rootProvider = { [dir] in dir }
        presenter.makeListing = { FileListing(root: $0, timeLimit: 0) }
        var runs: [FileSearchRun] = []
        presenter.onRun = { runs.append($0) }
        presenter.present()

        // A first search, cut short, is what makes "Search deeper" offered. It
        // closes the panel, which is then opened again.
        presenter.query = "needle"
        presenter.commit()
        await settleAsync("the first run", on: presenter) { runs.count == 1 }
        presenter.present()
        XCTAssertTrue(presenter.canSearchDeeper)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        self.window = window
        let host = NSHostingView(
            rootView: FileSearchView(presenter: presenter)
        )
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = host

        let field = try await queryField(in: host)
        XCTAssertTrue(window.makeFirstResponder(field))
        await turn()
        // Taking first responder selects the text, which a key would replace.
        field.currentEditor()?.selectedRange = NSRange(
            location: field.stringValue.utf16.count, length: 0
        )

        // Typed through the window, which shows the events arrive.
        try send("s", keyCode: 1, to: window)
        await settleAsync("the key to reach the query", on: presenter) {
            presenter.query == "needles"
        }
        try send("\u{7F}", keyCode: 51, to: window)
        await settleAsync("the key to be taken back", on: presenter) {
            presenter.query == "needle"
        }
        XCTAssertFalse(window.isVisible)

        // A plain Return would run the short search again.
        try send(
            "\r", keyCode: Keystroke.Key.ret, modifiers: .option, to: window
        )

        await settleAsync("the deeper search to finish", on: presenter) {
            runs.count == 2
        }
        await turn()
        XCTAssertEqual(presenter.query, "needle", "no newline reached the field")
        let deeper = try XCTUnwrap(runs.dropFirst().first)
        XCTAssertTrue(deeper.coversWholeFolder)
        XCTAssertEqual(
            deeper.files.map(\.relativePath), ["alpha/one.rb", "top.rb"]
        )
    }

    // MARK: - Helpers

    private func send(
        _ characters: String, keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [], to window: NSWindow
    ) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: keyCode
                )
            )
            window.sendEvent(event)
        }
    }

    /// The query field, once SwiftUI has built it.
    private func queryField(in host: NSView) async throws -> NSTextField {
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            if let field = textFields(in: host).first(
                where: {
                    $0.placeholderString == "Find in every file under this folder"
                }
            ) {
                return field
            }
            await turn()
        }
        return try XCTUnwrap(nil as NSTextField?, "no query field was built")
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview -> [NSTextField] in
            if let field = subview as? NSTextField { return [field] }
            return textFields(in: subview)
        }
    }

    private func turn() async {
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}
