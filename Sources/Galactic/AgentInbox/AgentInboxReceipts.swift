import Foundation

/// The receipt of each inbox message a host typed and hasn't seen taken, so a
/// record that comes late is still found.
public struct AgentInboxReceipts {
    public struct Send {
        public let prompt: String
        public let receipt: ClaudeTranscriptReceipt
    }

    private var sends: [UUID: Send] = [:]

    public init() {}

    /// Call as anything is typed into the session. `entryIDs` are the inbox
    /// entries it carries, none for other sends; `queued` is all the inbox holds.
    public mutating func typing(
        _ prompt: String,
        receipt: ClaudeTranscriptReceipt?,
        for entryIDs: [UUID],
        queued: [UUID]
    ) {
        let waiting = Set(queued)
        // A record could now be either's, so the earlier message keeps its mark.
        sends = sends.filter {
            waiting.contains($0.key) && !$0.value.receipt.couldClaim(prompt)
        }
        receipt?.skipWritten()
        for id in entryIDs {
            sends[id] = receipt.map { Send(prompt: prompt, receipt: $0) }
        }
    }

    public func hasArrived(_ entryID: UUID) -> Bool {
        sends[entryID]?.receipt.hasArrived() ?? false
    }

    /// Forgets these entries and answers what was typed for them, each once.
    @discardableResult
    public mutating func remove(_ entryIDs: [UUID]) -> [Send] {
        var seen: Set<ObjectIdentifier> = []
        return entryIDs.compactMap { sends.removeValue(forKey: $0) }
            .filter { seen.insert(ObjectIdentifier($0.receipt)).inserted }
    }
}
