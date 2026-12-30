import Foundation
import XCTest

@testable import Galactic

/// How long a typed message is given before it's marked, through the whole
/// gesture at its shipped timings. These take as long as they describe.
final class AgentInboxPatienceTests: XCTestCase {

    private final class Host: AgentInboxHost {
        let backend = StubBackend()
        private let harness = StubHarness()
        /// The bodies the agent has shown it took.
        var taken: Set<String> = []
        var alive = true

        init() {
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

    override func setUp() {
        inbox = AgentInbox()
        host = Host()
        consumer = AgentInboxConsumer(inbox: inbox, host: host)
        for body in ["first", "second"] {
            inbox.enqueue(
                AgentInboxEntry(
                    body: body, sourceLabel: "test", delivery: .standalone,
                    retry: .resubmit))
        }
    }

    /// Ends the polling the last delivery left on the main queue.
    override func tearDown() {
        host.alive = false
    }

    private func run(for seconds: TimeInterval) {
        let done = expectation(description: "time passed")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            done.fulfill()
        }
        wait(for: [done], timeout: seconds + 5)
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
        let started = Date()
        consumer.wake()

        run(for: oldTotal - 0.3 - Date().timeIntervalSince(started))

        XCTAssertEqual(inbox.entries.map(\.state), [.ready, .ready])
        XCTAssertTrue(consumer.isDelivering, "the head stays out")
        XCTAssertEqual(host.backend.written, ["first "])
        XCTAssertEqual(
            host.backend.bytesWritten.count,
            SessionSubmit.maxSubmitRetries + 1,
            "submit is pressed as before, and then nothing")

        run(for: 2)

        XCTAssertEqual(inbox.entries.first?.state, .stalled)
        XCTAssertEqual(
            host.backend.written, ["first ", "second "],
            "typed once, and only then what's behind it")
    }

    func testASignAtFifteenSecondsIsAcceptedWithOneTyping() {
        let first = inbox.entries[0].id
        consumer.wake()
        run(for: 15)
        XCTAssertEqual(inbox.entries.first?.id, first)

        host.taken = ["first"]
        run(for: 0.5)

        XCTAssertEqual(inbox.entries.map(\.body), ["second"])
        XCTAssertEqual(
            host.backend.written.filter { $0 == "first " }.count, 1)
    }
}
