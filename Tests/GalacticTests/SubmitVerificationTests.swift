import AppKit
import XCTest
@testable import Galactic

/// Whether an automated prompt was actually taken.
///
/// The mechanism exists because readiness is not observable from this side of
/// the PTY: the keyboard protocol flag, bytes received, screen content under
/// three anchors, output silence, and the agent's own readiness hook were each
/// measured and each reported ready against a prompt that did not exist. The
/// only honest answer is the agent reporting receipt, which arrives late — so
/// these pin the two ways that lateness can be mishandled.
final class SubmitVerificationTests: XCTestCase {

    /// Drive acceptance by hand rather than through a real hook.
    private final class Agent {
        var accepted = false
        var alive = true
        var turnRunning = false

        var verification: SubmitVerification {
            SubmitVerification(
                isAccepted: { self.accepted },
                isAlive: { self.alive }
            )
        }

        /// A host that says not to press while a turn is running.
        var holdingVerification: SubmitVerification {
            SubmitVerification(
                isAccepted: { self.accepted },
                isAlive: { self.alive },
                mayPress: { !self.turnRunning }
            )
        }
    }

    private let clock = ManualClock()

    /// Shipped timings unless a case says otherwise.
    private lazy var harness = StubHarness(on: clock)

    /// Run past a shortened verification bound and return the harness used.
    private func pastTheBound(
        _ configure: (StubHarness, StubBackend) -> Void
    ) -> StubBackend {
        let quick = StubHarness.quick(on: clock)
        // A bare carriage return, so the resubmit inside a retry takes the
        // path that needs no keyboard protocol and the test is not timing
        // against a kitty wait it does not care about.
        quick.bytes = [0x0D]
        // One retry, so the count of presses is decided by the policy rather
        // than by how many shortened rounds happen to fit in the window.
        quick.retries = 1
        let backend = StubBackend()
        configure(quick, backend)

        clock.advance(by: quick.verifyTimeout + 0.3)
        return backend
    }

    // MARK: - Opting out

    /// The supported opt-out is a nil value, not a skipped call — so a host
    /// that has no acceptance signal still has the mechanism wired.
    func testNilVerificationNeverPressesAnything() {
        let backend = StubBackend()
        backend.verifySubmission(
            harness: harness, verification: nil
        )
        clock.runToEnd()
        XCTAssertTrue(
            backend.written.isEmpty && backend.bytesWritten.isEmpty,
            "opting out must not type or press anything"
        )
    }

    // MARK: - The accepted case

    func testAnAcceptedPromptIsNeverResubmitted() {
        let backend = StubBackend()
        let agent = Agent()
        agent.accepted = true

        backend.verifySubmission(
            harness: harness, verification: agent.verification
        )
        clock.runToEnd()
        XCTAssertTrue(
            backend.bytesWritten.isEmpty,
            "a prompt the agent confirmed must not be submitted again"
        )
    }

    /// Confirmation that lands late but inside the bound must still count.
    func testLateAcceptanceInsideTheBoundStillCounts() {
        let backend = StubBackend()
        let agent = Agent()

        backend.verifySubmission(
            harness: harness, verification: agent.verification
        )
        clock.advance(by: harness.verifyTimeout - 0.1)
        XCTAssertTrue(
            backend.bytesWritten.isEmpty, "still waiting, so nothing pressed yet"
        )

        agent.accepted = true
        clock.runToEnd()
        XCTAssertTrue(
            backend.bytesWritten.isEmpty,
            "confirmation after a delay is still confirmation"
        )
    }

    // MARK: - The lost case

    /// An unconfirmed prompt gets the submit key again and nothing else. If
    /// the text is still in the composer this sends it; if the prompt already
    /// went, the composer is empty and the keystroke does nothing — measured
    /// against Claude Code, idle and mid-turn. A retyped copy is what doubled
    /// prompts whose confirmation was only late.
    func testAnUnconfirmedPromptIsResubmittedNeverRetyped() {
        let agent = Agent()
        let backend = pastTheBound { quick, backend in
            backend.verifySubmission(
                harness: quick,
                verification: agent.verification
            )
        }
        XCTAssertTrue(
            backend.written.isEmpty, "a retry must never write the text again"
        )
        XCTAssertEqual(
            backend.bytesWritten, [[0x0D]],
            "a retry presses the harness's submit bytes, once per retry"
        )
    }

    // MARK: - Detection is separate from retry

    /// A caller that declines the resubmit still learns the bound passed.
    func testReportOnlyNoticesTheLossWithoutPressingAnything() {
        let agent = Agent()
        var reported: SubmitOutcome?
        let backend = pastTheBound { quick, backend in
            backend.verifySubmission(
                harness: quick,
                verification: agent.verification,
                retry: .reportOnly,
                watchRounds: 1,
                outcome: { reported = $0 }
            )
        }
        XCTAssertTrue(
            backend.written.isEmpty && backend.bytesWritten.isEmpty,
            "reportOnly must neither type nor press"
        )
        XCTAssertEqual(reported, .unconfirmed)
    }

    /// A caller that says nothing about retry gets the resubmit.
    func testResubmitIsTheDefault() {
        let agent = Agent()
        let backend = pastTheBound { quick, backend in
            backend.verifySubmission(
                harness: quick,
                verification: agent.verification
            )
        }
        XCTAssertFalse(
            backend.bytesWritten.isEmpty,
            "omitting the policy must still recover a swallowed submit"
        )
    }

    /// A nil verification outranks the policy. There is nothing to detect
    /// without a signal, so reportOnly has nothing to report.
    func testNilVerificationIsInertUnderEitherPolicy() {
        let backend = pastTheBound { quick, backend in
            backend.verifySubmission(
                harness: quick,
                verification: nil, retry: .reportOnly
            )
        }
        XCTAssertTrue(
            backend.written.isEmpty && backend.bytesWritten.isEmpty,
            "no signal means no work of any kind"
        )
    }

    /// The ceiling is the harness's answer, not a shared constant. Zero
    /// retries means the first loss is final.
    func testTheRetryCeilingComesFromTheHarness() {
        let agent = Agent()
        let backend = pastTheBound { quick, backend in
            quick.retries = 0
            backend.verifySubmission(
                harness: quick,
                verification: agent.verification
            )
        }
        XCTAssertTrue(
            backend.bytesWritten.isEmpty,
            "a harness that allows no retries must not get one anyway"
        )
    }

    // MARK: - A press held while a turn runs

    /// What a watch made of a just-typed prompt.
    private final class Watched {
        let backend = StubBackend()
        var outcome: SubmitOutcome?
    }

    /// Watches a just-typed prompt, at the default ladder of two presses and
    /// three rounds.
    private func watch(
        _ agent: Agent, pacing: TimeInterval? = nil
    ) -> Watched {
        let quick = StubHarness.quick(on: clock)
        quick.bytes = [0x0D]
        if let pacing { quick.pacing = pacing }
        let watched = Watched()
        watched.backend.verifySubmission(
            harness: quick,
            verification: agent.holdingVerification,
            outcome: { watched.outcome = $0 })
        return watched
    }

    /// The turn starts in the pause before the first extra press: the check is
    /// read as the press goes out, not when it was decided on.
    func testATurnStartingAfterTypingGetsNoExtraPress() {
        let agent = Agent()
        // Decided on at 0.2s, pressed half a second after that.
        let watched = watch(agent, pacing: 0.5)
        clock.advance(by: 0.5)
        agent.turnRunning = true
        clock.runToEnd()
        XCTAssertEqual(watched.backend.bytesWritten, [])
        XCTAssertEqual(watched.outcome, .unconfirmed)
    }

    /// 0.2s, two presses of 0.3s each, then two more rounds of three.
    func testWithPressesHeldTheMarkStillComesAtTheFullTotal() {
        let agent = Agent()
        agent.turnRunning = true
        let watched = watch(agent)
        clock.advance(by: 2.55)
        XCTAssertNil(watched.outcome, "marked before the full total")
        clock.advance(by: 0.1)
        XCTAssertEqual(watched.outcome, .unconfirmed)
    }

    func testASignWhilePressesAreHeldIsAccepted() {
        let agent = Agent()
        agent.turnRunning = true
        let watched = watch(agent)
        clock.advance(by: 1.5)
        agent.accepted = true
        clock.runToEnd()
        XCTAssertEqual(watched.outcome, .accepted)
        XCTAssertEqual(watched.backend.bytesWritten, [])
    }

    func testWithNoTurnRunningSubmitIsPressedAsBefore() {
        let watched = watch(Agent())
        clock.runToEnd()
        XCTAssertEqual(watched.backend.bytesWritten, [[0x0D], [0x0D]])
        XCTAssertEqual(watched.outcome, .unconfirmed)
    }

    /// A dead session is not something to keep typing into.
    func testADeadSessionStopsTheLoop() {
        let backend = StubBackend()
        let agent = Agent()
        agent.alive = false

        backend.verifySubmission(
            harness: harness, verification: agent.verification
        )
        clock.runToEnd()
        XCTAssertTrue(
            backend.bytesWritten.isEmpty,
            "a session that has gone away must not be retried into"
        )
    }

    // MARK: - The main queue

    /// A shipped harness brings no clock, so it polls on the main queue.
    func testAHarnessWithNoClockOfItsOwnPollsOnTheMainQueue() {
        let backend = StubBackend()
        var asked = 0
        var reported: SubmitOutcome?
        let done = expectation(description: "reported")

        backend.verifySubmission(
            harness: ClaudeCodeHarness(),
            verification: SubmitVerification(
                isAccepted: {
                    asked += 1
                    return asked > 1
                },
                isAlive: { true }),
            outcome: {
                reported = $0
                done.fulfill()
            })

        XCTAssertEqual(asked, 1, "the next look waits its turn on the queue")
        wait(for: [done], timeout: ChildWait.limit)
        XCTAssertEqual(reported, .accepted)
    }

    /// The bound runs out by the machine's clock, not only a test's.
    func testAWaitOnTheMainQueueGivesUpByItself() {
        let quick = StubHarness.quick()
        quick.retries = 0
        let backend = StubBackend()
        let agent = Agent()
        var reported: SubmitOutcome?
        let done = expectation(description: "reported")

        backend.verifySubmission(
            harness: quick, verification: agent.verification, watchRounds: 1,
            outcome: {
                reported = $0
                done.fulfill()
            })

        wait(for: [done], timeout: ChildWait.limit)
        XCTAssertEqual(reported, .unconfirmed)
    }
}
