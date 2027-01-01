import Foundation
import XCTest

@testable import Galactic

/// How long a typed message is given before it's marked, through the whole
/// gesture at its shipped timings, on a clock the test drives.
final class AgentInboxPatienceTests: XCTestCase {

    private final class Host: AgentInboxHost {
        let backend = StubBackend()
        private let harness: StubHarness
        /// The bodies the agent has shown it took.
        var taken: Set<String> = []
        var alive = true

        init(clock: ManualClock) {
            harness = StubHarness(on: clock)
            harness.bytes = [0x0D]
            backend.kitty = true
            backend.output = true
            backend.drawn = true
        }

        var canSendNow: Bool { alive }

        func deliver(
            _ unit: AgentInboxUnit, accepted report: @escaping (Bool) -> Void
        ) {
            backend.deliverPrompt(
                unit.body,
                harness: harness,
                isAlive: { self.alive },
                verification: SubmitVerification(
                    isAccepted: { self.taken.contains(unit.body) },
                    isAlive: { self.alive }),
                outcome: { report($0 == .accepted) })
        }
    }

    private var inbox: AgentInbox!
    private var host: Host!
    private var consumer: AgentInboxConsumer!
    private let clock = ManualClock()

    override func setUp() {
        inbox = AgentInbox()
        host = Host(clock: clock)
        consumer = AgentInboxConsumer(inbox: inbox, host: host)
        for body in ["first", "second"] {
            inbox.enqueue(
                AgentInboxEntry(
                    body: body, sourceLabel: "test", delivery: .standalone,
                    retry: .resubmit))
        }
    }

    /// What three typings took, each a submit and its retries.
    private var oldTotal: TimeInterval {
        Double(
            AgentInboxConsumer.attemptCeiling
                * (SessionSubmit.maxSubmitRetries + 1))
            * (SessionSubmit.inputPacingDelay
                + SessionSubmit.submitVerifyTimeout)
    }

    func testTheMarkComesNoSoonerThanThreeTypingsTook() {
        XCTAssertEqual(oldTotal, 18.9, accuracy: 0.001)
        consumer.wake()

        clock.advance(by: oldTotal - 0.3)

        XCTAssertEqual(inbox.entries.map(\.state), [.ready, .ready])
        XCTAssertTrue(consumer.isDelivering, "the head stays out")
        XCTAssertEqual(host.backend.written, ["first "])
        XCTAssertEqual(
            host.backend.bytesWritten.count,
            SessionSubmit.maxSubmitRetries + 1,
            "submit is pressed as before, and then nothing")

        clock.advance(by: 2)

        XCTAssertEqual(inbox.entries.first?.state, .stalled)
        XCTAssertEqual(
            host.backend.written, ["first ", "second "],
            "typed once, and only then what's behind it")
    }

    func testASignAtFifteenSecondsIsAcceptedWithOneTyping() {
        let first = inbox.entries[0].id
        consumer.wake()
        clock.advance(by: 15)
        XCTAssertEqual(inbox.entries.first?.id, first)

        host.taken = ["first"]
        clock.advance(by: 0.5)

        XCTAssertEqual(inbox.entries.map(\.body), ["second"])
        XCTAssertEqual(
            host.backend.written.filter { $0 == "first " }.count, 1)
    }
}
