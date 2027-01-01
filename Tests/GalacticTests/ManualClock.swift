import Foundation
import XCTest

@testable import Galactic

/// Time that passes only when a test says so.
final class ManualClock {
    private var nanoseconds = 0
    private var waiting: [(due: Int, work: () -> Void)] = []

    var submitClock: SubmitClock {
        SubmitClock(
            now: { self.now },
            after: { self.after($0, $1) })
    }

    private var now: Date {
        Date(timeIntervalSinceReferenceDate: Double(nanoseconds) / 1e9)
    }

    func after(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        // A microsecond late: a real timer never fires at its deadline exactly.
        waiting.append((nanoseconds + Self.nanoseconds(delay) + 1_000, work))
    }

    /// Runs, in order, what falls due in the next `seconds` (to a millisecond),
    /// and whatever that work schedules inside them.
    func advance(by seconds: TimeInterval) {
        let end = nanoseconds + Self.nanoseconds(seconds)
        run(through: end + 1_000_000)
        nanoseconds = max(nanoseconds, end)
    }

    /// Runs until nothing is left waiting, so every watch has ended.
    func runToEnd(file: StaticString = #filePath, line: UInt = #line) {
        run(through: nanoseconds + Self.nanoseconds(3600))
        XCTAssertTrue(
            waiting.isEmpty, "something never stops waiting",
            file: file, line: line)
    }

    private func run(through end: Int) {
        while let next = waiting.indices.min(
            by: { waiting[$0].due < waiting[$1].due }), waiting[next].due <= end
        {
            let (due, work) = waiting.remove(at: next)
            nanoseconds = due
            work()
        }
    }

    private static func nanoseconds(_ seconds: TimeInterval) -> Int {
        Int((seconds * 1e9).rounded())
    }
}
