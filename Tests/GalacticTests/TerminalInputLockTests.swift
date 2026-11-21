import AppKit
import XCTest

@testable import Galactic

/// The person's input refused while a terminal is locked, the Escape that still
/// gets through, and the second Escape that never does.
///
/// Every refusal is paired with the same input reaching the child while
/// unlocked, so a gate that wrote nothing for an unrelated reason cannot pass.
@MainActor
final class TerminalInputLockTests: XCTestCase {

    /// Records what would have gone to the child instead of writing it.
    private final class RecordingTermView: GalacticSwiftTermView {
        var sent: [[UInt8]] = []

        override func send(data: ArraySlice<UInt8>) {
            sent.append(Array(data))
        }
    }

    private func makeView() -> RecordingTermView {
        RecordingTermView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    }

    /// Switch the child to the kitty keyboard protocol, under which Escape is
    /// encoded and written straight from `keyDown` with no window needed.
    private func enableKittyKeyboard(_ view: RecordingTermView) {
        view.feed(text: "\u{1b}[>1u")
        XCTAssertFalse(
            view.terminal.keyboardEnhancementFlags.isEmpty,
            "precondition: the kitty protocol is on")
    }

    private func key(
        _ characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        at timestamp: TimeInterval = 0,
        isARepeat: Bool = false
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isARepeat,
            keyCode: keyCode)!
    }

    private func escape(at timestamp: TimeInterval = 0, isARepeat: Bool = false)
        -> NSEvent
    {
        key("\u{1b}", keyCode: Keystroke.Key.esc, at: timestamp,
            isARepeat: isARepeat)
    }

    private func controlC() -> NSEvent {
        key("c", keyCode: 8, modifiers: .control)
    }

    // MARK: - The lock

    func testAControlKeyReachesTheChildOnlyWhileUnlocked() {
        let view = makeView()
        view.keyDown(with: controlC())
        XCTAssertEqual(view.sent, [[3]], "precondition: unlocked, it is written")

        view.sent = []
        view.isUserInputLocked = true
        view.keyDown(with: controlC())
        XCTAssertTrue(view.sent.isEmpty)
    }

    /// Dictation and the emoji palette arrive here without any key press.
    func testInsertedTextIsRefusedWhileLocked() {
        let view = makeView()
        let noRange = NSRange(location: NSNotFound, length: 0)
        view.insertText("typed", replacementRange: noRange)
        XCTAssertEqual(view.sent, [Array("typed".utf8)])

        view.sent = []
        view.isUserInputLocked = true
        view.insertText("typed", replacementRange: noRange)
        XCTAssertTrue(view.sent.isEmpty)
    }

    func testABareEscapeStillReachesTheChildWhileLocked() {
        let view = makeView()
        enableKittyKeyboard(view)
        view.isUserInputLocked = true

        view.keyDown(with: escape())

        XCTAssertEqual(view.sent.count, 1)
    }

    func testAModifiedEscapeIsRefusedWhileLocked() {
        let view = makeView()
        enableKittyKeyboard(view)
        view.isUserInputLocked = true

        view.keyDown(
            with: key("\u{1b}", keyCode: Keystroke.Key.esc, modifiers: .shift))

        XCTAssertTrue(view.sent.isEmpty)
    }

    /// The lock is on the person, not on the terminal: a host still delivers
    /// its own prompts.
    func testTextWrittenInCodeIsUnaffected() {
        let view = makeView()
        view.isUserInputLocked = true

        view.send(txt: "from the host")

        XCTAssertEqual(view.sent, [Array("from the host".utf8)])
    }

    func testMouseReportingIsOffWhileLockedAndRestoredAfter() {
        let view = makeView()
        XCTAssertTrue(view.allowMouseReporting, "precondition")

        view.isUserInputLocked = true
        XCTAssertFalse(view.allowMouseReporting)

        view.isUserInputLocked = false
        XCTAssertTrue(view.allowMouseReporting)
    }

    /// Restoring puts back what the host had chosen, not a blanket true.
    func testUnlockingRestoresAHostsOwnChoiceOfNoMouseReporting() {
        let view = makeView()
        view.allowMouseReporting = false

        view.isUserInputLocked = true
        view.isUserInputLocked = false

        XCTAssertFalse(view.allowMouseReporting)
    }

    func testTheBackendForwardsTheLockToItsView() throws {
        let backend = SwiftTermBackend(
            frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let view = try XCTUnwrap(backend.view as? GalacticSwiftTermView)

        backend.isUserInputLocked = true
        backend.blocksDoubleEscape = true

        XCTAssertTrue(view.isUserInputLocked)
        XCTAssertTrue(view.blocksDoubleEscape)
        XCTAssertTrue(backend.isUserInputLocked)
    }

    // MARK: - The double Escape

    func testASecondEscapeInsideTheWindowIsDropped() {
        let view = makeView()
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(view.admitsKeyDown(escape(at: 10.2)))
    }

    /// Measured from the last Escape let through, not the last one pressed: the
    /// child only ever saw the first, so a third press after the window is a
    /// fresh single press to it.
    func testTheWindowRunsFromTheLastEscapeLetThrough() {
        let view = makeView()
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(view.admitsKeyDown(escape(at: 10.4)))
        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.6)))
    }

    func testAHeldDownEscapeRepeatsAreDropped() {
        let view = makeView()
        view.blocksDoubleEscape = true

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(view.admitsKeyDown(escape(at: 20.0, isARepeat: true)))
    }

    func testBothEscapesPassWhenNotBlocking() {
        let view = makeView()
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.1)))
    }

    func testOtherKeysAreUntouchedByTheEscapeBlock() {
        let view = makeView()
        view.blocksDoubleEscape = true

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertTrue(view.admitsKeyDown(controlC()))
    }

    /// Control-[ is the Escape byte to a terminal, so it counts toward the
    /// window like the Escape key does.
    func testControlBracketInsideTheWindowIsDropped() {
        let view = makeView()
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(
            view.admitsKeyDown(
                key("[", keyCode: 33, modifiers: .control, at: 10.2)))
    }

    func testAModifiedEscapeInsideTheWindowIsDropped() {
        let view = makeView()
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(
            view.admitsKeyDown(
                key("\u{1b}", keyCode: Keystroke.Key.esc, modifiers: .shift,
                    at: 10.2)))
    }

    /// With Option as Meta one Option-Escape writes two Escapes.
    func testOptionEscapeIsDroppedWhileBlocking() {
        let view = makeView()
        view.blocksDoubleEscape = true
        let optionEscape = key(
            "\u{1b}", keyCode: Keystroke.Key.esc, modifiers: .option, at: 10.0)

        XCTAssertFalse(view.admitsKeyDown(optionEscape))

        view.blocksDoubleEscape = false
        XCTAssertTrue(view.admitsKeyDown(optionEscape), "precondition: passes when not blocking")
    }

    /// The host's monitor asks before the view decides; asking must not spend
    /// the window, or the press it asked about would be dropped.
    func testAskingWhetherAnEscapeWouldBeAdmittedRecordsNothing() {
        let view = makeView()
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        XCTAssertTrue(view.wouldAdmitKeyDown(escape(at: 10.0)))
        XCTAssertTrue(view.admitsKeyDown(escape(at: 10.0)))
        XCTAssertFalse(view.wouldAdmitKeyDown(escape(at: 10.2)))
    }

    /// End to end through `keyDown`, locked: one Escape interrupts, the
    /// double press never arrives.
    func testWhileLockedOnlyTheFirstOfTwoQuickEscapesIsWritten() {
        let view = makeView()
        enableKittyKeyboard(view)
        view.isUserInputLocked = true
        view.blocksDoubleEscape = true
        view.doubleEscapeWindow = 0.5

        view.keyDown(with: escape(at: 10.0))
        view.keyDown(with: escape(at: 10.1))

        XCTAssertEqual(view.sent.count, 1)
    }

    // MARK: - Panes

    func testAPaneThatSaysNothingIsNotLocked() {
        XCTAssertFalse(StubPane().isUserInputLocked)
    }
}
