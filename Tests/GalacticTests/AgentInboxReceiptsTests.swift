import Foundation
import XCTest

@testable import Galactic

/// Which typed message a transcript record may be credited to. The receipt
/// asked here is the one the live check polls just after typing and the late
/// check reads afterwards.
final class AgentInboxReceiptsTests: XCTestCase {

    private var directory: URL!
    private var transcript: URL!
    private var ledger = AgentInboxReceipts()
    private var queued: [UUID] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-receipts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        transcript = directory.appendingPathComponent("session.jsonl")
        FileManager.default.createFile(atPath: transcript.path, contents: Data())
        ledger = AgentInboxReceipts()
        queued = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Fixtures

    private func append(_ object: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(0x0A)
        let handle = try FileHandle(forWritingTo: transcript)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    private func appendPrompt(_ text: String) throws {
        try append(["type": "user", "message": ["content": text]])
    }

    private func appendTaken(_ text: String) throws {
        try append([
            "type": "attachment",
            "attachment": ["type": "queued_command", "prompt": text],
        ])
    }

    private func receipt(for prompt: String) -> ClaudeTranscriptReceipt {
        ClaudeTranscriptReceipt(transcript: transcript, prompt: prompt)
    }

    /// Types a prompt, and answers the receipt a live check would poll.
    @discardableResult
    private func type(
        _ prompt: String, for entry: UUID? = nil
    ) -> ClaudeTranscriptReceipt {
        let receipt = receipt(for: prompt)
        if let entry, !queued.contains(entry) { queued.append(entry) }
        ledger.typing(
            prompt, receipt: receipt, for: entry.map { [$0] } ?? [],
            queued: queued)
        return receipt
    }

    // MARK: - Without text

    func testATextlessEnqueueNeverCountsLiveOrLate() throws {
        let entry = UUID()
        let live = type("read message 41", for: entry)

        try append(["type": "queue-operation", "operation": "enqueue"])

        XCTAssertFalse(live.hasArrived())
        XCTAssertFalse(ledger.hasArrived(entry))

        try appendTaken("read message 41")

        XCTAssertTrue(live.hasArrived(), "the record of its taking does")
        XCTAssertTrue(ledger.hasArrived(entry))
    }

    // MARK: - Several taken at once

    func testSeveralMessagesTakenAtOnceAreEachFound() throws {
        let ids = [UUID(), UUID(), UUID()]
        for (number, id) in ids.enumerated() {
            type("read message \(number + 41).", for: id)
        }

        for number in 41...43 { try appendTaken("read message \(number).") }

        XCTAssertEqual(ids.map(ledger.hasArrived), [true, true, true])
    }

    // MARK: - A later typing that could be taken for an earlier one

    func testALaterTypingWithTheSameFirstLineLeavesTheEarlierMark() throws {
        let first = UUID(), second = UUID()
        type("[1]\n> the first line quoted", for: first)
        type("[1]\n> another line quoted", for: second)

        try appendPrompt("[1]\n> another line quoted")

        XCTAssertFalse(ledger.hasArrived(first))
        XCTAssertTrue(ledger.hasArrived(second))
    }

    /// Its record would start with the earlier message's whole first line.
    func testALaterTypingThatBeginsAsAnEarlierOneDoesToo() throws {
        let first = UUID()
        type("read message 4", for: first)
        type("read message 41", for: UUID())

        try appendPrompt("read message 41")

        XCTAssertFalse(ledger.hasArrived(first))
    }

    func testTheSameCommandTypedLaterLeavesTheEarlierMark() throws {
        let first = UUID()
        type("/galaxy:recall one", for: first)
        type("/galaxy:recall two", for: UUID())

        try appendPrompt("<command-name>/galaxy:recall</command-name>")

        XCTAssertFalse(ledger.hasArrived(first))
    }

    func testASendFromOutsideTheInboxCountsAsALaterTyping() throws {
        let entry = UUID()
        type("/handoff", for: entry)
        ledger.typing("/handoff", receipt: nil, for: [], queued: queued)

        try appendPrompt("<command-name>/handoff</command-name>")

        XCTAssertFalse(ledger.hasArrived(entry))
    }

    func testAnUnrelatedTypingLeavesTheEarlierMessageLookedFor() throws {
        let entry = UUID()
        type("read message 41", for: entry)
        type("read message 42", for: UUID())
        ledger.typing("/handoff", receipt: nil, for: [], queued: queued)

        try appendPrompt("read message 41")

        XCTAssertTrue(ledger.hasArrived(entry))
    }

    /// Sent again by hand: still the one message.
    func testAMessageTypedAgainIsStillLookedFor() throws {
        let entry = UUID()
        type("read message 41", for: entry)
        type("read message 41", for: entry)

        try appendPrompt("read message 41")

        XCTAssertTrue(ledger.hasArrived(entry))
    }

    // MARK: - Before the typing

    /// A host takes the receipt, then waits to write: what lands in between
    /// is an earlier typing's.
    func testARecordFromBeforeTheTypingDoesNotCount() throws {
        let entry = UUID()
        let early = receipt(for: "read message 41")
        try appendPrompt("read message 41")

        ledger.typing(
            "read message 41", receipt: early, for: [entry], queued: [entry])

        XCTAssertFalse(early.hasArrived())
        XCTAssertFalse(ledger.hasArrived(entry))
    }
}
