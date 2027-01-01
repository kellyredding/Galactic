import AppKit
import XCTest
@testable import Galactic

/// When a host may type at a child.
///
/// Answered wrongly three times, each time by a signal that looked like
/// readiness and was not. The keyboard protocol goes up early in startup and
/// is never taken back down. Received output is cleared per process, but a
/// child's first bytes are terminal setup, so it lands at the same instant.
/// Visible content arrives when an input layer does, but a restarted child
/// inherits a screen that already has the last one's output on it.
///
/// Each is wrong in a way the others are not, so the gate requires all three.
/// These pin every one of those failure modes.
final class InputReadinessTests: XCTestCase {

    private let clock = ManualClock()

    /// Give the bounded poll room to run several intervals.
    private func settle(_ turns: Int) {
        clock.advance(by: Double(turns) * SessionSubmit.kittyPollInterval)
    }

    /// Shipped timings unless a case says otherwise — these pin behaviour,
    /// not bounds.
    private lazy var harness = StubHarness(on: clock)

    private func readiness(
        kitty: Bool, output: Bool, drawn: Bool
    ) -> (backend: StubBackend, answered: () -> Bool?) {
        let backend = StubBackend()
        backend.kitty = kitty
        backend.output = output
        backend.drawn = drawn
        var answer: Bool?
        backend.whenAcceptingInput(harness: harness) { answer = $0 }
        return (backend, { answer })
    }

    // MARK: - All three are required

    func testReadyOnlyWhenALiveChildHasDrawnAndCanDecode() {
        let (_, answered) = readiness(kitty: true, output: true, drawn: true)
        settle(1)
        XCTAssertEqual(
            answered(), true,
            "a live child that has drawn and decodes is ready to be typed at"
        )
    }

    /// The protocol goes up early in a program's startup; a gate satisfied by
    /// that alone types into nothing.
    func testProtocolUpButNothingDrawnIsNotReady() {
        let (backend, answered) = readiness(
            kitty: true, output: true, drawn: false)
        settle(2)
        XCTAssertNil(
            answered(),
            "a blank screen must not report ready just because the protocol is up"
        )
        // The poll holds its backend weakly, and stops without one.
        withExtendedLifetime(backend) {}
    }

    /// The failure that survived the previous fix. Received output is fresh,
    /// but a child's opening bytes are terminal setup — so this state is a
    /// started child that has not yet drawn, and typing at it loses the text.
    func testOutputReceivedButNothingDrawnIsNotReady() {
        let (backend, answered) = readiness(
            kitty: true, output: true, drawn: false)
        settle(2)
        XCTAssertNil(
            answered(),
            "the child's first bytes are setup, not an input layer"
        )
        withExtendedLifetime(backend) {}
    }

    /// The inherited screen. Content is on display, but it belongs to the
    /// child that just died — nothing has come from the one now starting.
    func testDrawnContentFromAPreviousLifecycleIsNotReady() {
        let (backend, answered) = readiness(
            kitty: true, output: false, drawn: true)
        settle(2)
        XCTAssertNil(
            answered(),
            "a screen the new child inherited is not evidence the new child ran"
        )
        withExtendedLifetime(backend) {}
    }

    /// Something is drawing, but a chord written now would be discarded rather
    /// than decoded.
    func testDrawnButProtocolDownIsNotReady() {
        let (backend, answered) = readiness(
            kitty: false, output: true, drawn: true)
        settle(2)
        XCTAssertNil(
            answered(),
            "a drawn screen must not report ready while the chord is undecodable"
        )
        withExtendedLifetime(backend) {}
    }

    // MARK: - It resolves once the child catches up

    /// The real sequence: flags and first bytes land together, and the paint
    /// follows a beat later. Only the last of those may open the gate.
    func testBecomesReadyWhenTheChildFinallyDraws() {
        let backend = StubBackend()
        backend.kitty = true
        backend.output = true
        var answer: Bool?
        backend.whenAcceptingInput(harness: harness) { answer = $0 }
        settle(1)
        XCTAssertNil(answer, "started but still blank, so still waiting")

        backend.drawn = true
        settle(2)
        XCTAssertEqual(
            answer, true, "the wait should resolve on the next poll after paint"
        )
    }

    // MARK: - The chord's own wait

    private let chord = Array("\u{1b}[13;16u".utf8)

    /// A chord written before the protocol is up is discarded, so submit waits.
    func testAChordWaitsForTheProtocol() {
        harness.bytes = chord
        let backend = StubBackend()
        backend.submitPrompt(harness: harness)
        settle(2)
        XCTAssertEqual(backend.bytesWritten, [], "written before it's read")

        backend.kitty = true
        settle(2)
        XCTAssertEqual(backend.bytesWritten, [chord])
    }

    func testAChordIsWrittenAnywayOnceItsWaitGivesUp() {
        harness.bytes = chord
        let backend = StubBackend()
        backend.submitPrompt(harness: harness)
        clock.advance(by: harness.readinessTimeout - 0.1)
        XCTAssertEqual(backend.bytesWritten, [], "given up on too soon")

        clock.advance(by: 0.2)
        XCTAssertEqual(backend.bytesWritten, [chord])
    }

    // MARK: - Failing open

    /// A wait that never resolved would strand every automated prompt behind a
    /// child that is merely slow. Reporting not-ready is the signal; writing
    /// anyway is the behaviour, because a late write beats no write.
    func testGivingUpReportsNotReadyRatherThanNeverAnswering() {
        let quick = StubHarness.quick(on: clock)
        let backend = StubBackend()
        var answer: Bool?
        backend.whenAcceptingInput(harness: quick) { answer = $0 }

        clock.advance(by: quick.readinessTimeout + 0.3)

        XCTAssertEqual(
            answer, false,
            "the gate must answer even when the child never becomes ready"
        )
    }

    /// The bound is the harness's to state, not the seam's. A harness that
    /// starts fast must not be waited on for another program's startup.
    func testTheReadinessBoundComesFromTheHarness() {
        let quick = StubHarness.quick(on: clock)
        let backend = StubBackend()
        var answer: Bool?
        backend.whenAcceptingInput(harness: quick) { answer = $0 }

        clock.advance(by: quick.readinessTimeout + 0.2)

        XCTAssertEqual(
            answer, false,
            "the wait must end on the harness's bound, not a shared constant"
        )
    }
}
