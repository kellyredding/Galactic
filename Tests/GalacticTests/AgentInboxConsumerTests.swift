import Foundation
import XCTest

@testable import Galactic

/// The consumer's whole job is knowing when *not* to send, so most of this
/// asserts refusals.
@MainActor
final class AgentInboxConsumerTests: XCTestCase {

    private func entry(
        _ body: String,
        delivery: AgentInboxEntry.Delivery = .standalone
    ) -> AgentInboxEntry {
        AgentInboxEntry(
            body: body,
            sourceLabel: "test",
            delivery: delivery,
            retry: .resubmit)
    }

    // MARK: - Sending

    func testItDrainsWhenTheHostPermits() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.autoReport = true
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("message"))

        consumer.wake()

        XCTAssertEqual(host.delivered.map(\.body), ["message"])
        XCTAssertTrue(inbox.isEmpty, "an accepted unit leaves the queue")
    }

    /// The drain loop. Several standalone commands go one per wake until the
    /// queue is empty, rather than each waiting on an unrelated signal.
    func testItDrainsRepeatedlyUntilEmpty() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.autoReport = true
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("first"))
        inbox.enqueue(entry("second"))
        inbox.enqueue(entry("third"))

        consumer.wake()

        XCTAssertEqual(
            host.delivered.map(\.body), ["first", "second", "third"])
        XCTAssertTrue(inbox.isEmpty)
    }

    func testAcceptanceRetiresEveryEntryInACoalescedUnit() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.autoReport = true
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("first", delivery: .coalescable))
        inbox.enqueue(entry("second", delivery: .coalescable))

        consumer.wake()

        XCTAssertEqual(host.delivered.count, 1, "they travelled together")
        XCTAssertTrue(inbox.isEmpty)
    }

    // MARK: - Refusing

    func testItDeclinesWhenTheHostSaysNotNow() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.canSendNow = false
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("message"))

        consumer.wake()

        XCTAssertTrue(host.delivered.isEmpty)
        XCTAssertEqual(
            inbox.entries.first?.attempts, 0,
            "declining to send is not a failed attempt")
    }

    /// Waking with nothing to do must not reach the host at all — a queue of
    /// held rows would otherwise spend a delivery on nothing.
    func testItDoesNothingWhenThereIsNoWork() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)

        consumer.wake()

        XCTAssertTrue(host.delivered.isEmpty)
    }

    /// The structural gate: no live session means no host means nothing drains.
    /// Asserted by letting the host go and waking anyway.
    func testAVanishedHostStrandsNothingAndSendsNothing() {
        let inbox = AgentInbox()
        var host: StubAgentInboxHost? = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host!)
        inbox.enqueue(entry("message"))

        host = nil
        consumer.wake()

        XCTAssertEqual(
            inbox.entries.count, 1,
            "the message waits rather than being consumed by nobody")
    }

    // MARK: - Overlap

    /// Two wakes in the same frame must not deliver the same message twice.
    /// The host here holds its delivery open, which is exactly the window a
    /// real one occupies while it waits for an acceptance report.
    func testItNeverOverlapsDeliveries() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("first"))
        inbox.enqueue(entry("second"))

        consumer.wake()
        consumer.wake()
        consumer.wake()

        XCTAssertEqual(host.delivered.count, 1)
        XCTAssertTrue(consumer.isDelivering)
    }

    func testTheNextUnitGoesOnceTheFirstReports() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("first"))
        inbox.enqueue(entry("second"))

        consumer.wake()
        host.report(true)

        XCTAssertEqual(host.delivered.map(\.body), ["first", "second"])
        XCTAssertTrue(
            consumer.isDelivering,
            "reporting the first hands the second straight out — the loop does "
                + "not wait for another wake")
        XCTAssertEqual(inbox.entries.map(\.body), ["second"])
    }

    /// A doubled callback is a doubled message, so the second report is
    /// discarded rather than trusted.
    func testASecondReportFromTheHostIsIgnored() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("first"))
        inbox.enqueue(entry("second"))

        consumer.wake()
        host.reportTwice(true)

        XCTAssertEqual(
            host.delivered.map(\.body), ["first", "second"],
            "the doubled report must not push a third delivery")
    }

    // MARK: - Failure

    func testAFailedAttemptKeepsTheEntryAndCountsIt() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("message"))

        consumer.wake()
        host.report(false)

        XCTAssertEqual(inbox.entries.count, 1)
        XCTAssertEqual(inbox.entries.first?.attempts, 1)
    }

    /// A missing report usually means a slow record, so a second typing would
    /// hand the agent a second copy.
    func testAnUnconfirmedMessageIsTypedOnceAndMarked() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.autoReport = false
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("message"))

        consumer.wake()

        XCTAssertEqual(host.delivered.count, 1, "typed once")
        XCTAssertEqual(inbox.entries.first?.state, .stalled)
        XCTAssertFalse(consumer.isDelivering)

        consumer.wake()

        XCTAssertEqual(host.delivered.count, 1, "no later wake types it again")
    }

    /// Nothing written is not an attempt: the message is still owed.
    func testAMessageThatWasNeverTypedKeepsItsPlace() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.types = false
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("message"))

        consumer.wake()
        host.report(false)

        XCTAssertEqual(host.delivered.count, 1, "not handed straight back")
        XCTAssertEqual(inbox.entries.first?.state, .ready)
        XCTAssertEqual(inbox.entries.first?.attempts, 0)

        consumer.wake()

        XCTAssertEqual(host.delivered.count, 2, "the next wake hands it out")
    }

    /// A stalled entry must not block the queue behind it — the failure that
    /// stalls one is a missed report, so the agent may already have it.
    func testAStalledEntryDoesNotBlockWhatFollows() {
        let inbox = AgentInbox()
        let host = StubAgentInboxHost()
        host.autoReport = false
        let consumer = AgentInboxConsumer(inbox: inbox, host: host)
        inbox.enqueue(entry("stalls"))
        consumer.wake()

        host.autoReport = true
        inbox.enqueue(entry("later"))
        consumer.wake()

        XCTAssertEqual(host.delivered.last?.body, "later")
        XCTAssertEqual(
            inbox.entries.map(\.body), ["stalls"],
            "the stalled row stays visible, the new one went")
    }
}
