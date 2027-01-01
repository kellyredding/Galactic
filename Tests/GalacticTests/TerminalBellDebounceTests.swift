import XCTest
@testable import Galactic

/// Collapsing a burst of bells into one.
///
/// The behaviour that matters is not "fires less often" but *which* attempt
/// survives and when the next one may: a gate that restarts on every dropped
/// attempt goes silent under a continuous stream, and a window shorter than the
/// response lets a second bell begin while the first is still on screen.
final class TerminalBellDebounceTests: XCTestCase {

    /// Short enough to keep the suite quick, long enough that a same-runloop
    /// burst lands well inside it.
    private let window: TimeInterval = 0.2

    @MainActor
    func testTheFirstBellRuns() async {
        let debounce = TerminalBellDebounce(window: window)
        var runs = 0

        debounce.fire { runs += 1 }
        await drainMainQueue()

        XCTAssertEqual(runs, 1, "a bell with nothing in flight must be heard")
    }

    /// The burst this exists for — a rapid stream of BEL bytes.
    @MainActor
    func testABurstInsideTheWindowIsCollapsedToOne() async {
        let debounce = TerminalBellDebounce(window: window)
        var runs = 0

        for _ in 0..<10 { debounce.fire { runs += 1 } }
        await drainMainQueue()

        XCTAssertEqual(
            runs, 1,
            "ten bells inside one window are one perceived bell"
        )
    }

    @MainActor
    func testABellAfterTheWindowRunsAgain() async {
        let debounce = TerminalBellDebounce(window: window)
        var runs = 0

        debounce.fire { runs += 1 }
        await drainMainQueue()
        await passMainQueueTimer(window)
        debounce.fire { runs += 1 }
        await drainMainQueue()

        XCTAssertEqual(runs, 2, "the gate must open again once the window passes")
    }

    /// The regression a naive implementation invites: resetting the deadline on
    /// every attempt. Under a continuous stream that never reopens the gate, so
    /// a terminal ringing steadily would go silent instead of ringing once per
    /// window.
    @MainActor
    func testDroppedAttemptsDoNotExtendTheWindow() async {
        let debounce = TerminalBellDebounce(window: window)
        var runs = 0

        debounce.fire {
            runs += 1
            // Falls due after a gate that holds to its first deadline, and
            // before one that the attempts below have restarted.
            DispatchQueue.main.asyncAfter(deadline: .now() + self.window) {
                XCTAssertEqual(
                    runs, 1, "every attempt inside the window is dropped")
                debounce.fire { runs += 1 }
            }
            // Puts those attempts measurably later than that timer.
            usleep(100_000)
        }
        // Queued before the first bell runs, so ahead of the gate's timer.
        for _ in 0..<4 { debounce.fire { runs += 1 } }

        await drainMainQueue()
        await passMainQueueTimer(window)
        await drainMainQueue()

        XCTAssertEqual(
            runs, 2,
            "the window is measured from the accepted run, not the last attempt"
        )
    }

    /// Callers hand this engine callbacks that touch AppKit, so where the body
    /// runs is part of the contract rather than an implementation detail.
    func testTheBodyRunsOnTheMainQueue() async {
        let debounce = TerminalBellDebounce(window: window)
        var ranOnMain = false

        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                debounce.fire { ranOnMain = Thread.isMainThread }
                // Behind the bell's own hop, so it runs after the body.
                DispatchQueue.main.async { next.resume() }
            }
        }

        XCTAssertTrue(
            ranOnMain,
            "a bell delivered off the main thread must still respond on it"
        )
    }

    /// Two panes of the same session hold separate gates; one ringing must not
    /// silence the other.
    @MainActor
    func testSeparateGatesDoNotInterfere() async {
        let session = TerminalBellDebounce(window: window)
        let shell = TerminalBellDebounce(window: window)
        var sessionRuns = 0
        var shellRuns = 0

        session.fire { sessionRuns += 1 }
        shell.fire { shellRuns += 1 }
        await drainMainQueue()

        XCTAssertEqual(sessionRuns, 1)
        XCTAssertEqual(shellRuns, 1, "a sibling pane's bell is a separate event")
    }
}
