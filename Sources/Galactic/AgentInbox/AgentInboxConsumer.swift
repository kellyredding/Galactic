import Foundation

/// Drains an inbox into a live agent session.
///
/// Bound to a session rather than to an application, and that is the whole
/// safety argument: **its existence is the gate.** A session with no agent has
/// no consumer, so nothing can drain into a terminal that is not there. That is
/// structural, where a check at each call site is something a future call site
/// can forget.
///
/// The division of labour is worth stating plainly, because it is what keeps
/// the timing bug from coming back. The host wakes this liberally — on every
/// signal that anything might have changed — and this gates strictly, asking
/// the host once, at the moment of use, whether a prompt can be read. Waking
/// too often is cheap. Waking too rarely strands the queue until something
/// unrelated happens to knock it loose.
///
/// Not actor-isolated, matching the queue and both hosts. See `AgentInbox`.
public final class AgentInboxConsumer {

    /// How many typings' worth of time an unconfirmed message is watched before
    /// it's marked (`deliverPrompt`'s `watchRounds`). It is typed only once: no
    /// sign usually means a slow record, so a retype is a second copy.
    public static let attemptCeiling = 3

    private let inbox: AgentInbox

    /// Weak, so that a session tearing down takes its consumer's reach with it.
    /// The host owns this object; a strong reference back would mean neither
    /// ever went away, and a consumer outliving its terminal is the one thing
    /// the binding is here to prevent.
    private weak var host: AgentInboxHost?

    /// The entries out with the host, from handover until it reports. Not a
    /// lock — it is what stops two wakes in the same frame delivering the same
    /// message twice.
    private var delivering: Set<UUID> = []
    private var inFlight: Bool { !delivering.isEmpty }

    public init(inbox: AgentInbox, host: AgentInboxHost) {
        self.inbox = inbox
        self.host = host
    }

    /// Whether a unit is out with the host right now.
    public var isDelivering: Bool { inFlight }

    /// Whether a message the reader picked could go out this instant.
    ///
    /// Both halves of the answer live here and nowhere else: the host knows
    /// whether the agent can read a prompt, and this object knows whether the
    /// drain is already holding one. A control consulting either alone would be
    /// wrong exactly when it mattered.
    public var canSendNow: Bool {
        !inFlight && host?.canSendNow == true
    }

    /// Why the reader may not send by hand at all, from the host, or nil.
    public var manualSendRefusal: String? { host?.manualSendRefusal }

    /// What became of a send the reader asked for by hand.
    ///
    /// `refused` and `unconfirmed` are kept apart because the honest thing to
    /// say about them differs: nothing at all was written in the first case, so
    /// trying again shortly is free, while in the second the message may be
    /// sitting in the agent right now with only its report lost — the reason the
    /// queue never types it again. Collapsing the two would invite a reader to
    /// re-send something already delivered.
    public enum ManualSendOutcome: Equatable {
        case delivered
        /// Nothing was written. `reason` says why, when anything can.
        case refused(reason: String?)
        case unconfirmed
    }

    /// Deliver one entry now, because the reader asked for it.
    ///
    /// One already taken is retired, not typed, and one typed and unconfirmed
    /// is marked so. It never forces past `inFlight` or `canSendNow`: writing
    /// into a blocker once put three copies of a comment into a question form.
    public func sendNow(
        id: UUID,
        outcome: @escaping (ManualSendOutcome) -> Void
    ) {
        // Ahead of every other check: a reader who may not send is told so,
        // not that the agent is busy.
        if let refusal = manualSendRefusal {
            outcome(.refused(reason: refusal))
            return
        }
        // Ahead of the gates, since taking back a mark types nothing.
        if retireLate(inbox.entries.filter { $0.id == id }) {
            outcome(.delivered)
            return
        }
        guard !inFlight,
            let host,
            host.canSendNow,
            let unit = AgentInboxSelection.unit(for: id, in: inbox.entries)
        else {
            let reason =
                inFlight
                ? "another message is going out"
                : host.flatMap { $0.canSendNow ? nil : $0.sendBlockReason }
            outcome(.refused(reason: reason))
            return
        }

        delivering = Set(unit.entryIDs)

        // Same double-report guard as the drain path, for the same reason.
        var settled = false

        host.deliver(unit) { [weak self] accepted in
            guard let self, !settled else { return }
            settled = true

            self.delivering = []

            guard accepted else {
                if self.host?.wasTyped(unit) != false,
                    self.inbox.entries.contains(where: {
                        $0.id == id && $0.state != .stalled
                    })
                {
                    self.inbox.recordAttemptFailure(unit, ceiling: 1)
                }
                outcome(.unconfirmed)
                return
            }

            self.retire(unit)
            outcome(.delivered)

            // The agent just confirmed it took a prompt, so the surface is
            // known to be one that accepts them — let the ordinary drain carry
            // on from here rather than waiting for an unrelated signal.
            self.wake()
        }
    }

    /// Whether the reader can release what is blocking sends.
    public var canReleaseBlock: Bool {
        host?.canReleaseBlock == true
    }

    /// Release a block the host believes is a lost readiness signal, then
    /// carry on draining. See `AgentInboxHost.releaseBlock`.
    public func releaseBlock(
        force: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard let host, host.canReleaseBlock else {
            completion(false)
            return
        }
        host.releaseBlock(force: force) { [weak self] released in
            if released { self?.wake() }
            completion(released)
        }
    }

    /// Retire what was typed, went unconfirmed, and has since turned out taken.
    /// `wake()` does this; call it too on anything that doesn't wake.
    public func confirmLateArrivals() {
        _ = retireLate(inbox.entries)
    }

    private func retireLate(_ entries: [AgentInboxEntry]) -> Bool {
        guard let host else { return false }
        let late = entries.filter {
            $0.attempts > 0 && !delivering.contains($0.id)
                && host.hasSinceArrived($0.id)
        }.map(\.id)
        guard !late.isEmpty else { return false }
        late.forEach { inbox.remove(id: $0) }
        host.didDeliver(late)
        return true
    }

    private func retire(_ unit: AgentInboxUnit) {
        inbox.complete(unit)
        host?.didDeliver(unit.entryIDs)
    }

    /// Try to make progress.
    ///
    /// Safe to call often and from anywhere. Every guard here is a reason not
    /// to send, and they are checked in cost order: something already in
    /// flight, a host that has gone away, a host that says not now, and finally
    /// nothing to send.
    public func wake() {
        confirmLateArrivals()

        guard !inFlight,
            let host,
            host.canSendNow,
            let unit = inbox.nextUnit()
        else { return }

        delivering = Set(unit.entryIDs)

        // Guards against a host that reports twice. A second report would
        // otherwise retire entries that the first report already replaced —
        // and since this callback is where delivery is decided, a duplicate
        // here is a duplicate message.
        var settled = false

        host.deliver(unit) { [weak self] accepted in
            guard let self, !settled else { return }
            settled = true

            self.delivering = []

            guard accepted else {
                // Nothing written, so it keeps its place; waking here would
                // hand it straight back.
                guard self.host?.wasTyped(unit) != false else { return }

                // Never typed again: Claude Code is usually just slow to
                // record it, and a retype sends a second copy.
                self.inbox.recordAttemptFailure(unit, ceiling: 1)
                self.wake()
                return
            }

            self.retire(unit)

            // A success can continue the drain: the agent just confirmed it
            // takes prompts, so several standalone commands empty the queue
            // one per confirmation.
            self.wake()
        }
    }
}
