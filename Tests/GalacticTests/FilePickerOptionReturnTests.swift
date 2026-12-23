import AppKit
import SwiftUI
import XCTest

@testable import Galactic

/// ⌥↩ sent to the real view while the query field has the caret. A text field
/// reads that chord as "insert a newline", so only the key itself can show
/// that the picker gets it first.
///
/// The window is never ordered in, and the events are handed to it directly.
@MainActor
final class FilePickerOptionReturnTests: XCTestCase {

    private var dir: URL!
    private var window: NSWindow!
    private var presenter: FilePickerPresenter!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picker-option-return-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("alpha"),
            withIntermediateDirectories: true
        )
        try Data("x".utf8).write(to: dir.appendingPathComponent("alpha/one.rb"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("top.rb"))
    }

    override func tearDown() async throws {
        presenter?.dismiss()
        window?.contentView = nil
        window = nil
        presenter = nil
        try? FileManager.default.removeItem(at: dir)
        try await super.tearDown()
    }

    func testOptionReturnSearchesDeeperAndLeavesTheQueryAlone() async throws {
        let presenter = FilePickerPresenter()
        self.presenter = presenter
        presenter.rootProvider = { [dir] in dir }
        presenter.makeListing = { FileListing(root: $0, timeLimit: 0) }
        var opened = 0
        presenter.onOpen = { _ in opened += 1 }
        presenter.present()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        self.window = window
        let host = NSHostingView(
            rootView: FilePickerView(presenter: presenter)
        )
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = host

        let field = try await queryField(in: host)
        XCTAssertTrue(window.makeFirstResponder(field))
        await turn()

        // Typed through the window, which shows the events arrive.
        try send("t", keyCode: 17, to: window)
        try send("o", keyCode: 31, to: window)
        await settleAsync("the row to be offered", on: presenter) {
            presenter.query == "to" && presenter.deeper == .offered
                && !presenter.isReading
                && presenter.rows.map(\.relativePath) == ["top.rb"]
        }

        // The arrows share the field's key handling, so this shows it is live
        // in a window that is not the key one.
        try send(
            "\u{F701}", keyCode: 125, modifiers: [.numericPad, .function],
            to: window
        )
        await settleAsync("the arrow to be handled", on: presenter) {
            presenter.isDeeperSelected
        }
        try send(
            "\u{F700}", keyCode: 126, modifiers: [.numericPad, .function],
            to: window
        )
        await settleAsync("the highlight to come back", on: presenter) {
            !presenter.isDeeperSelected
        }
        XCTAssertFalse(window.isVisible)

        // With the highlight on a file, a plain Return would open it.
        try send(
            "\r", keyCode: Keystroke.Key.ret, modifiers: .option, to: window
        )

        // The row is gone once everything has been read.
        await settleAsync("the deeper search to finish", on: presenter) {
            presenter.deeper == .none
        }
        await turn()
        XCTAssertEqual(presenter.query, "to", "no newline reached the field")
        XCTAssertEqual(field.stringValue, "to")
        XCTAssertNil(presenter.levelsRead, "the rest of the folder was read")
        XCTAssertEqual(presenter.readCount, 3)
        XCTAssertEqual(opened, 0)
        XCTAssertTrue(presenter.isPresented)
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
                where: { $0.placeholderString == "Open a file" }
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
