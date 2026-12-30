import Foundation
import XCTest

@testable import Galactic

/// A mark of "unconfirmed" that turns out wrong is taken back, from the
/// transcript, without typing anything.
@MainActor
final class AgentInboxLateArrivalTests: XCTestCase {

    /// Types into nothing and never hears back in time, the way a host does on
    /// a loaded machine. Its receipts read a real transcript file.
    private final class SlowHost: AgentInboxHost {
        let transcript: URL
        var canSendNow = true
        var receipts = AgentInboxReceipts()
        weak var inbox: AgentInbox?
        private(set) var typed: [String] = []
        private(set) var delivered: [[UUID]] = []
        /// Which of those the inbox still held as each was reported.
        private(set) var stillQueued: [[UUID]] = []
        var open: [(Bool) -> Void] = []
        /// Holds each delivery open instead of reporting it unconfirmed.
        var holds = false

        init(transcript: URL) { self.transcript = transcript }

        func deliver(
            _ unit: AgentInboxUnit, accepted: @escaping (Bool) -> Void
        ) {
            type(unit.body, for: unit.entryIDs)
            if holds { open.append(accepted) } else { accepted(false) }
        }

        func type(_ prompt: String, for entryIDs: [UUID] = []) {
            receipts.typing(
                prompt,
                receipt: ClaudeTranscriptReceipt(
                    transcript: transcript, prompt: prompt),
                for: entryIDs, queued: inbox?.entries.map(\.id) ?? [])
            typed.append(prompt)
        }

        func hasSinceArrived(_ entryID: UUID) -> Bool {
            receipts.hasArrived(entryID)
        }

        func didDeliver(_ entryIDs: [UUID]) {
            delivered.append(entryIDs)
            let queued = Set(inbox?.entries.map(\.id) ?? [])
            stillQueued.append(entryIDs.filter(queued.contains))
        }
    }

    private var directory: URL!
    private var inbox: AgentInbox!
    private var host: SlowHost!
    private var consumer: AgentInboxConsumer!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("late-arrival-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        let transcript = directory.appendingPathComponent("session.jsonl")
        FileManager.default.createFile(atPath: transcript.path, contents: Data())
        inbox = AgentInbox()
        host = SlowHost(transcript: transcript)
        host.inbox = inbox
        consumer = AgentInboxConsumer(inbox: inbox, host: host)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func enqueue(
        _ body: String, delivery: AgentInboxEntry.Delivery = .standalone
    ) -> UUID {
        let entry = AgentInboxEntry(
            body: body, sourceLabel: "test", delivery: delivery,
            retry: .resubmit)
        inbox.enqueue(entry)
        return entry.id
    }

    private func record(_ object: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(0x0A)
        let handle = try FileHandle(forWritingTo: host.transcript)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    private func recordPrompt(_ text: String) throws {
        try record(["type": "user", "message": ["content": text]])
    }

    private func recordTextlessEnqueue() throws {
        try record(["type": "queue-operation", "operation": "enqueue"])
    }

    func testAMessageWhoseSignComesLateIsTypedOnceThenLeaves() throws {
        let id = enqueue("read message 41")
        consumer.wake()
        XCTAssertEqual(inbox.entries.first?.state, .stalled)

        try recordPrompt("read message 41")
        consumer.confirmLateArrivals()

        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(host.typed, ["read message 41"])
        XCTAssertEqual(host.delivered, [[id]])
        XCTAssertEqual(host.stillQueued, [[]], "gone before it is reported")
    }

    func testAWakeTakesTheMarkBackEvenWhileTheAgentIsBusy() throws {
        _ = enqueue("read message 41")
        consumer.wake()
        try recordPrompt("read message 41")
        host.canSendNow = false

        consumer.wake()

        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(host.typed.count, 1)
        XCTAssertEqual(host.stillQueued, [[]], "gone before it is reported")
    }

    func testAMessageThatNeverShowsIsTypedOnceAndStaysUnconfirmed() throws {
        _ = enqueue("read message 41")

        consumer.wake()
        try recordPrompt("something else")
        consumer.wake()
        consumer.confirmLateArrivals()

        XCTAssertEqual(host.typed.count, 1)
        XCTAssertEqual(inbox.entries.map(\.state), [.stalled])
        XCTAssertEqual(host.delivered, [])
    }

    func testSendNowOnAMessageTakenSinceTypesNothing() throws {
        let id = enqueue("read message 41")
        consumer.wake()
        try recordPrompt("read message 41")

        var reported: AgentInboxConsumer.ManualSendOutcome?
        consumer.sendNow(id: id) { reported = $0 }

        XCTAssertEqual(reported, .delivered)
        XCTAssertEqual(host.typed.count, 1)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(host.delivered, [[id]])
        XCTAssertEqual(host.stillQueued, [[]], "gone before it is reported")
    }

    /// A marked message sent again by hand and taken this time.
    func testAnAcceptedResendLeavesBeforeItIsReported() {
        let id = enqueue("read message 41")
        consumer.wake()
        host.holds = true
        consumer.sendNow(id: id) { _ in }

        host.open.removeFirst()(true)

        XCTAssertEqual(host.delivered, [[id]])
        XCTAssertEqual(host.stillQueued, [[]], "gone before it is reported")
    }

    /// The same, for a message a reader held after it was marked.
    func testAPausedMessageTakenSinceLeavesToo() throws {
        let id = enqueue("read message 41")
        consumer.wake()
        inbox.setState(.paused, for: id)
        try recordPrompt("read message 41")

        consumer.confirmLateArrivals()

        XCTAssertTrue(inbox.isEmpty)
    }

    /// One being sent by hand is the host's until it reports.
    func testAnEntryBeingSentIsLeftToItsReport() throws {
        let id = enqueue("read message 41")
        consumer.wake()
        host.holds = true
        consumer.sendNow(id: id) { _ in }
        try recordPrompt("read message 41")

        consumer.confirmLateArrivals()

        XCTAssertEqual(inbox.entries.map(\.id), [id])
        host.open.removeFirst()(true)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(host.delivered, [[id]], "an accepted send says so too")
    }

    func testATextlessEnqueueLeavesTheMark() throws {
        _ = enqueue("read message 41")
        consumer.wake()

        try recordTextlessEnqueue()
        consumer.wake()

        XCTAssertEqual(inbox.entries.map(\.state), [.stalled])
        XCTAssertEqual(host.delivered, [])
    }

    /// The record could be either's, so it isn't the marked message's.
    func testALaterTypingWithTheSameFirstLineLeavesTheMark() throws {
        let first = enqueue("read message 41")
        consumer.wake()
        host.type("read message 41")

        try recordPrompt("read message 41")
        consumer.wake()

        XCTAssertEqual(inbox.entries.map(\.id), [first])
    }

    func testEveryEntryOfACoalescedSendLeavesTogether() throws {
        _ = enqueue("first", delivery: .coalescable)
        _ = enqueue("second", delivery: .coalescable)
        let ids = inbox.entries.map(\.id)
        consumer.wake()
        XCTAssertEqual(inbox.entries.map(\.state), [.stalled, .stalled])

        try recordPrompt("first\n\n---\n\nsecond")
        consumer.wake()

        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(host.delivered, [ids])
        XCTAssertEqual(host.receipts.remove(ids).count, 1, "one typing")
    }

    func testReceiptsOfEntriesThatLeftTheInboxAreForgotten() throws {
        let id = enqueue("read message 41")
        consumer.wake()
        inbox.remove(id: id)

        host.type("/handoff ")

        XCTAssertTrue(host.receipts.remove([id]).isEmpty)
    }
}
