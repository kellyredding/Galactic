import Foundation

/// The two things only an application can answer about its own agent.
///
/// Everything else about the inbox is mechanism and lives here in Galactic.
/// What a host supplies is knowledge it alone has: whether its agent can read
/// a prompt at this instant, and how to put one in front of it.
///
/// Both are deliberately narrow. Nothing here asks a host what a message is,
/// what order things go in, or whether two of them may be joined — a host that
/// answered those would be a second implementation of the queue.
///
/// Not actor-isolated, matching the queue and both hosts. See `AgentInbox`.
public protocol AgentInboxHost: AnyObject {

    /// Whether the agent can read a prompt *right now*.
    ///
    /// Broader than "not mid-turn", on purpose. A host with its own post-reset
    /// sequences in flight answers false until they finish, which is what keeps
    /// a drain from racing them — and it does so without this file knowing such
    /// sequences exist.
    ///
    /// A false answer is always safe: the consumer wakes often, and the next
    /// wake costs nothing. A wrong true answer is the expensive one, because it
    /// spends a message on a prompt nobody can read.
    ///
    /// ### What this rests on
    ///
    /// The whole design assumes a turn ending means the agent is reachable —
    /// no form can be on screen, because a form belongs to a turn that has not
    /// finished. That assumption was tested by a message landing inside an open
    /// question form and it survived: the agent had genuinely not ended its
    /// turn. What had happened is that the host was reading a *different*
    /// session's turn end as its own.
    ///
    /// So the sharp edge is not "is turn-end safe" but "is this turn mine". A
    /// host whose hooks are installed where other agent sessions can run — a
    /// shared working directory, a tool that spawns its own short-lived
    /// sessions — will be told about turns it does not own, and every one of
    /// them looks exactly like its own. Filter those out at the source, before
    /// they reach turn state; nothing downstream can tell them apart.
    var canSendNow: Bool { get }

    /// Why `canSendNow` is false, worded for the reader, or nil. Shown when a
    /// send the reader asked for is refused, which otherwise reads the same
    /// whatever the cause.
    var sendBlockReason: String? { get }

    /// Why the reader may not send a message by hand at all right now, worded
    /// for them, or nil when they may.
    ///
    /// Separate from `canSendNow`, which is about whether the agent can read:
    /// this is about whether the reader is the one who gets to decide, as when
    /// something else is driving the agent and owns its queue. Automatic
    /// delivery is unaffected.
    var manualSendRefusal: String? { get }

    /// Deliver one unit and report whether the agent took it.
    ///
    /// `accepted` reports what the host observed, not what it hopes: false
    /// means no acceptance was reported inside the host's own window, which is
    /// not the same as the message being lost. The queue marks it unconfirmed
    /// and never types it again by itself, so make that window a long one:
    /// `deliverPrompt`'s default is.
    ///
    /// Call `accepted` exactly once. A host that never calls it leaves the
    /// consumer holding the queue.
    func deliver(
        _ unit: AgentInboxUnit,
        accepted: @escaping (Bool) -> Void
    )

    /// Whether the unit just reported as not accepted was typed at all. Answer
    /// false only when nothing was written: it then keeps its place in line.
    func wasTyped(_ unit: AgentInboxUnit) -> Bool

    /// Whether the agent has since shown it took this entry, left unconfirmed.
    /// `AgentInboxReceipts` answers it for Claude Code.
    func hasSinceArrived(_ entryID: UUID) -> Bool

    /// These entries have left the inbox as delivered.
    func didDeliver(_ entryIDs: [UUID])

    /// Whether the reader can release what is blocking sends: a readiness
    /// signal the host believes was lost. False for blocks only time ends.
    var canReleaseBlock: Bool { get }

    /// Release the block and answer whether it was released. Unforced, only
    /// when the host can confirm the agent is ready; forced, on the reader's
    /// word. Anything the agent still owes must go ahead of the queue.
    func releaseBlock(force: Bool, completion: @escaping (Bool) -> Void)
}

extension AgentInboxHost {
    public var sendBlockReason: String? { nil }

    public var manualSendRefusal: String? { nil }

    public func wasTyped(_ unit: AgentInboxUnit) -> Bool { true }

    public func hasSinceArrived(_ entryID: UUID) -> Bool { false }

    public func didDeliver(_ entryIDs: [UUID]) {}

    public var canReleaseBlock: Bool { false }

    public func releaseBlock(force: Bool, completion: @escaping (Bool) -> Void) {
        completion(false)
    }
}
