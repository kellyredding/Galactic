import AppKit
import SwiftTerm

/// Custom terminal view that extends LocalProcessTerminalView.
/// Intercepts terminal events (bell, scroll) without replacing
/// `terminalDelegate`, which would break SwiftTerm's internal
/// behavior. Process-lifecycle delegation is handled by the
/// owning `SwiftTermBackend` (which conforms to
/// `LocalProcessTerminalViewDelegate` and assigns itself as
/// `processDelegate` after constructing this view).
class GalacticSwiftTermView: LocalProcessTerminalView {
    /// Disable custom block glyph rendering on construction so
    /// block elements (U+2580–U+259F) and box drawing
    /// (U+2500–U+257F) fall through to CoreText font rendering,
    /// matching Terminal.app. Baked into init so callers don't
    /// have to remember to set it.
    /// Whether the child has written a single byte since the current process
    /// started.
    ///
    /// Answers freshness, not readiness, and is only useful alongside a check
    /// on what is actually drawn. A program's opening bytes are terminal setup
    /// rather than anything a user would see, so this goes true well before
    /// there is an input layer to type at.
    ///
    /// What it uniquely provides is that `beginProcessLifecycle()` clears it
    /// at each start, so it answers for this child rather than for this
    /// terminal. Every other signal available out here survives a restart: the
    /// keyboard protocol flags are pushed and never popped, and the screen a
    /// new child inherits still holds the last one's output.
    private(set) var hasReceivedOutput = false

    /// Called by the backend when a process is about to start, so output from
    /// the child that just died cannot be mistaken for the one about to run.
    func beginProcessLifecycle() {
        hasReceivedOutput = false
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        if !slice.isEmpty { hasReceivedOutput = true }
        super.dataReceived(slice: slice)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.customBlockGlyphs = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.customBlockGlyphs = false
    }

    /// Backend-agnostic flag honored by the
    /// `setNeedsDisplay(_:)` override below. The owning
    /// backend (`SwiftTermBackend`) flips this in response
    /// to `TerminalDisplayThrottle` events; the view
    /// itself has no knowledge of the throttle, of
    /// SidebarPreferences, or of why it's being paused.
    /// A second backend would expose an equivalent flag on
    /// its own view layer, or use its engine's native pause
    /// API, and consume the same throttle from its init.
    var displayPaused: Bool = false

    /// Suppress display invalidation when the backend has
    /// flagged us as paused. SwiftTerm fires this every
    /// time the buffer changes (per-PTY-chunk on a
    /// streaming session); with an active Claude session,
    /// that invalidation cadence keeps the runloop busy
    /// and competes with the SwiftUI commit during the
    /// sidebar toggle window. While `displayPaused` is
    /// true, drops silently; the backend triggers a
    /// catch-up redraw covering the full bounds when it
    /// unpauses.
    public override func setNeedsDisplay(_ invalidRect: NSRect) {
        // WARNING: this override can run BEFORE the view is fully
        // constructed. AppKit calls setNeedsDisplay(_:) during
        // super.init() — SwiftTerm's TerminalView.setup() sets
        // `wantsLayer`, which fires _updateLayerBackedness — while
        // SwiftTerm's `terminal` (an implicitly-unwrapped optional) is
        // still nil. Anything invoked from here MUST tolerate a nil
        // `terminal` (guard `terminal != nil` first) or it will trap
        // during session construction. The `displayPaused` stored
        // property read below is safe; helpers that touch `terminal`
        // are not.
        //
        // Keep the caret's visibility in sync with the scroll position on
        // every refresh — output- or scroll-driven (see
        // refreshCaretVisibility for why this is the chokepoint).
        refreshCaretVisibility()
        // Continuously enforce the auto-follow invariant: while following the
        // live tail (!userScrolling, no selection), keep the viewport pinned to
        // the bottom across ANY content change — not just the line-feeds
        // Terminal.scroll already re-pins. A re-pin scrolls the whole view, so
        // invalidate full bounds, not the partial rect the output chunk asked
        // for. Safe on every scroll path because scrollTo now updates
        // userScrolling before it refreshes (no following-but-drifted transient).
        let repinned = holdViewportAtLiveBottomIfFollowing()
        if displayPaused {
            return
        }
        super.setNeedsDisplay(repinned ? bounds : invalidRect)
    }

    // MARK: - Caret visibility

    /// The app's desired caret-hidden state, set via the backend's
    /// `setCaretHidden`. The session pane shows the native caret because it
    /// IS Claude's live prompt cursor; this records that intent so the
    /// scroll-based suppression below can layer on top without clobbering it.
    var appCaretHidden = false

    /// Recompute the native caret's visibility from the app's desired state
    /// and the current scroll position.
    ///
    /// The caret marks the live cursor, so it should only be visible when the
    /// viewport is pinned to the live bottom. While the user is reading
    /// scrollback (`yDisp < yBase`) it must stay hidden. SwiftTerm's
    /// `updateCursorPosition` re-adds and repositions the caret on every
    /// output-driven refresh with no scrollback awareness, so a process that
    /// moves the cursor while the user is scrolled up — e.g. Claude redrawing
    /// its in-place "thinking" status — would otherwise flash the caret back
    /// into the scrollback. Driving `isHidden` here (which
    /// `updateCursorPosition` never touches) holds the caret suppressed across
    /// those refreshes.
    func refreshCaretVisibility() {
        // AppKit invokes our setNeedsDisplay(_:) override during
        // super.init() — TerminalView.setup() sets `wantsLayer`, which
        // fires _updateLayerBackedness — before SwiftTerm assigns
        // `terminal`. That IUO is nil that early, so dereferencing it
        // here would trap. Bail until the terminal is wired up.
        guard terminal != nil else { return }
        let buffer = terminal.displayBuffer
        let scrolledIntoScrollback = buffer.yDisp < buffer.yBase
        caretView?.isHidden = appCaretHidden || scrolledIntoScrollback
    }

    /// Snap the viewport to the live bottom and guarantee the native
    /// caret is re-added, repositioned, and shown there. When actually
    /// scrolled, routes through `scrollTo` so SwiftTerm runs
    /// `updateDisplay` -> `updateCursorPosition` (a bare `yDisp = yBase`
    /// write skips that and leaves the caret removed or stale-framed).
    /// Shared by the scroll-wheel reach-bottom snap and the backend's
    /// `snapViewportToBottom` (scrollback-overlay return) so both behave
    /// identically; `refreshCaretVisibility` runs via the
    /// `setNeedsDisplay` override that either branch triggers.
    func snapToLiveBottom() {
        guard terminal != nil else { return }
        let buf = terminal.displayBuffer
        if buf.yDisp != buf.yBase {
            // scrollTo(row: yBase) clears scrolledUpByUser via the fork's
            // ungated reconciliation (yDisp == yBase after the move).
            scrollTo(row: buf.yBase, notifyAccessibility: false)
        } else {
            terminal.userScrolling = false
            terminal.scrolledUpByUser = false
            terminal.refresh(startRow: 0, endRow: terminal.rows)
            setNeedsDisplay(bounds)
        }
    }

    /// Re-assert live-bottom follow only when the user intends to be following.
    /// Gates on `scrolledUpByUser` — the gesture-sourced intent flag — NOT on
    /// `userScrolling`, which a transient selection can strand true while the
    /// viewport is actually at the bottom (the confirmed paste-drift cause).
    /// `scrolledUpByUser` is set only by real scroll gestures via `scrollTo`,
    /// so this is a no-op when the user has deliberately scrolled away — it
    /// never yanks a reader out of history — and otherwise routes through
    /// `snapToLiveBottom`, which itself no-ops when already pinned
    /// (`yDisp == yBase`) and corrects any drift off the bottom. Safe to call
    /// aggressively on host focus-class events; it only reapplies the user's
    /// own intent and never touches the child process.
    func reassertFollowIfIntended() {
        guard terminal != nil else { return }
        guard !terminal.scrolledUpByUser else { return }
        snapToLiveBottom()
        // snapToLiveBottom recomputes the caret synchronously, but during a
        // focus burst the view's layout/frame isn't settled yet, so the caret
        // can land stale until the next output. Defer one reposition to the
        // next runloop tick — after layout settles — so it snaps immediately.
        // Keystroke-free equivalent of the child repaint a Ctrl+L would force.
        DispatchQueue.main.async { [weak self] in self?.repositionCaret() }
    }

    /// Pasting into the live prompt is an unambiguous follow-intent signal, so
    /// clear `scrolledUpByUser` and re-pin. The async input-box growth that
    /// follows is then handled deterministically by the fork: a stranded
    /// `userScrolling` (e.g. from a click-and-hold selection) is cleared in
    /// `feedPrepare` before each growth feed, and `Terminal.scroll()` re-pins
    /// `yDisp` to `yBase` natively. No timer, no race — which is why the 0.1s
    /// one-shot and the bounded watchdog this method used to arm are gone.
    override func paste(_ sender: Any) {
        guard !isUserInputLocked else { return }
        super.paste(sender)
        terminal?.scrolledUpByUser = false
        reassertFollowIfIntended()
    }

    /// Short-circuit key view traversal — same fix as InlineEditField.
    /// When any NSView becomes first responder, AppKit may walk
    /// previousValidKeyView / nextValidKeyView to validate the target.
    /// With the ZStack architecture keeping all session views alive,
    /// each traversal walks thousands of SwiftUI-managed views.
    /// Returning nil stops the walk immediately.
    override var previousValidKeyView: NSView? { nil }
    override var nextValidKeyView: NSView? { nil }

    /// Callback invoked when terminal receives a bell (BEL character)
    var onBell: (() -> Void)?

    /// When true, becomeFirstResponder/resignFirstResponder suppress
    /// focus in/out escape sequences (mode 1004) to the PTY. Set during
    /// internal session switching to prevent Claude Code from responding
    /// to focus events and triggering false busy state.
    /// Self-clearing: each responder method clears its own flag after use.
    var suppressFocusEvents = false

    // MARK: - First Responder (focus event suppression)

    public override func becomeFirstResponder() -> Bool {
        let savedSendFocus = terminal.sendFocus
        if suppressFocusEvents {
            terminal.sendFocus = false
        }
        let result = super.becomeFirstResponder()
        terminal.sendFocus = savedSendFocus
        suppressFocusEvents = false
        return result
    }

    public override func resignFirstResponder() -> Bool {
        let savedSendFocus = terminal.sendFocus
        if suppressFocusEvents {
            terminal.sendFocus = false
        }
        let result = super.resignFirstResponder()
        terminal.sendFocus = savedSendFocus
        suppressFocusEvents = false
        return result
    }

    // MARK: - Bell

    /// Override bell() to intercept bell events without replacing terminalDelegate
    /// We don't call super.bell() because we handle all bell behavior through onBell callback
    public override func bell(source: Terminal) {
        onBell?()
    }

    // MARK: - Scroll Interception

    /// Callback invoked on scroll-wheel-up before the parent handles
    /// the event. Returns true if the event was consumed (scrollback
    /// overlay created), false to let the parent proceed normally.
    var onScrollUp: ((NSEvent) -> Bool)?

    /// Trackpad gesture lock: latched the moment yDisp reaches yBase
    /// during a scroll gesture; cleared on the next `phase == .began`.
    /// While set, all remaining events in the gesture (continued
    /// active scrolling, momentum tail, inertial rebound) are dropped
    /// — the viewport stays pinned to the bottom regardless of what
    /// inertia would have done. See the auto-follow invariants doc on
    /// `TerminalBackend` (invariant 3) for the contract this satisfies.
    ///
    /// Mouse wheel and knob drag don't use this latch. Wheel events
    /// have no `phase` data and no inertia; each click is a discrete
    /// intent. Knob drag goes through `scroll(toPosition:)` and
    /// `NSScroller`'s clamp at 1.0 makes the existing vendor path
    /// deterministic via the `atBottom` post-block in `scrollTo`.
    private var gestureLockedAtBottom: Bool = false

    public override func scrollWheel(with event: NSEvent) {
        if event.deltaY > 0, let callback = onScrollUp, callback(event) {
            return
        }

        let isTrackpadGesture =
            event.phase != [] || event.momentumPhase != []

        // Reset on a fresh trackpad gesture so the prior gesture's
        // lock doesn't carry over.
        if isTrackpadGesture && event.phase == .began {
            gestureLockedAtBottom = false
        }

        // Once locked, drop everything else from this trackpad
        // gesture. Mouse wheel events (no phase data) bypass this
        // guard since they're stateless per click.
        if isTrackpadGesture && gestureLockedAtBottom {
            return
        }

        // Inertia must not disengage follow while we are resting at
        // the live tail. A momentum-phase event that arrives while
        // the viewport is at the bottom and following (not
        // mid-gesture, not in scrollback) is an orphaned inertial
        // tail — never a deliberate scroll, because a real scroll
        // moves the viewport off the bottom during its active,
        // finger-down phase before momentum begins. Drop it so it
        // cannot nudge yDisp above yBase and silently kill auto-
        // follow. The latch above covers the downward-reach-bottom
        // case; this covers the resting-at-bottom case.
        if event.momentumPhase != [] {
            let buf = terminal.displayBuffer
            if !terminal.userScrolling && buf.yDisp >= buf.yBase {
                return
            }
        }

        let yDispBefore = terminal.displayBuffer.yDisp
        super.scrollWheel(with: event)

        let buf = terminal.displayBuffer
        // Only treat this event as "reach-bottom" if yDisp
        // actually moved downward this event AND landed at or
        // past yBase. Without the `> yDispBefore` half, an
        // at-bottom user starting a scroll-up gesture would
        // re-trigger the lock on every sub-line event (where
        // super ran but yDisp did not move), trapping them at
        // the bottom and blocking scrollback entirely.
        if buf.yDisp > yDispBefore && buf.yDisp >= buf.yBase {
            // Reached the bottom mid-gesture. Snap through the shared
            // path so the caret is re-shown/repositioned the same way as
            // the scrollback-overlay return, then (trackpad only) lock
            // out the momentum tail so inertia can't drift us back off
            // the bottom.
            snapToLiveBottom()
            if isTrackpadGesture {
                gestureLockedAtBottom = true
            }
        }
    }

    // MARK: - Auto-follow across text selection

    /// Restores live-tail following after a selection that began
    /// while the viewport was at the bottom.
    ///
    /// SwiftTerm freezes the viewport for the duration of a selection
    /// (so the anchor holds while output streams), and on clear sets
    /// `userScrolling = !atBottom`. When output arrives during the
    /// selection, the frozen viewport drifts below the live bottom —
    /// so that clear evaluation leaves auto-follow disengaged a few
    /// rows short, and nothing re-pins it because the feed-time
    /// recovery only fires at the exact bottom. The viewport then
    /// sticks just above the tail and never catches up.
    ///
    /// Mirroring the reflow re-pin: capture whether the viewport was
    /// following the live tail when the selection began, and on clear
    /// snap back to the bottom — but only when the user did not move
    /// the viewport during the selection. An unchanged `yDisp` means
    /// the gap is pure output drift, not an intentional scroll-away;
    /// a selection that began in scrollback, or one the user scrolled
    /// during, is left exactly where it ended.
    private var selectionStartedFollowing = false
    private var selectionStartYDisp = 0
    private var lastSelectionActive = false

    public override func selectionChanged(source: Terminal) {
        let buf = terminal.displayBuffer
        let wasActive = lastSelectionActive
        let nowActive = selection?.active ?? false

        // Capture follow intent before super freezes the viewport.
        if !wasActive && nowActive {
            selectionStartedFollowing =
                !terminal.userScrolling && buf.yDisp >= buf.yBase
            selectionStartYDisp = buf.yDisp
        }

        super.selectionChanged(source: source)

        let stillActive = selection?.active ?? false
        if wasActive && !stillActive {
            if selectionStartedFollowing,
               buf.yDisp == selectionStartYDisp,
               buf.yDisp < buf.yBase {
                buf.yDisp = buf.yBase
                terminal.userScrolling = false
                terminal.refresh(startRow: 0, endRow: terminal.rows)
                setNeedsDisplay(bounds)
            }
            selectionStartedFollowing = false
        }

        lastSelectionActive = stillActive
    }

    // MARK: - Auto-follow re-pin

    /// Continuously hold the viewport at the live bottom whenever the view is
    /// following the tail but has drifted off the bottom
    /// (`!userScrolling && yDisp < yBase`). Returns whether it moved the
    /// viewport, so the `setNeedsDisplay` caller can invalidate full bounds.
    ///
    /// `Terminal.scroll` only re-pins on a line-feed; a content change that
    /// drifts `yDisp` without one — e.g. the child (Claude) growing its input
    /// box after a bulk paste, repainted in place — leaves follow stuck above
    /// the new bottom. Enforcing the invariant on every refresh corrects that
    /// drift whatever its source, with no paste detection and no timing
    /// constant. The `!userScrolling` guard means a deliberate scroll is never
    /// fought; `scrollTo` updates that flag before it refreshes, so this never
    /// observes the transient mid-scroll lie.
    @discardableResult
    private func holdViewportAtLiveBottomIfFollowing() -> Bool {
        guard terminal != nil else { return false }
        let buf = terminal.displayBuffer
        let drifted = buf.yDisp < buf.yBase
        let gated = terminal.userScrolling || (selection?.active ?? false)
        guard !gated, drifted else { return false }
        buf.yDisp = buf.yBase
        terminal.refresh(startRow: 0, endRow: terminal.rows)
        return true
    }

    // MARK: - Live-prompt input snap

    /// Snap to the live bottom on genuine keyboard input into the prompt (the
    /// chosen policy). A navigation key (page-up / home) routes through
    /// `scrollTo` and sets `scrolledUpByUser`; a text key does not. So snapping
    /// only when this key did NOT scroll us up — and only when we weren't
    /// already parked by a deliberate gesture — captures typing while never
    /// yanking a reader who paged up or is parked in scrollback. The drift
    /// guard keeps it free when already pinned.
    public override func keyDown(with event: NSEvent) {
        guard admitsKeyDown(event) else { return }
        let wasScrolledUp = terminal?.scrolledUpByUser ?? false
        super.keyDown(with: event)
        guard let t = terminal, !t.scrolledUpByUser, !wasScrolledUp else { return }
        let buf = t.displayBuffer
        if buf.yDisp < buf.yBase {
            snapToLiveBottom()
        }
    }

    // MARK: - Input lock

    /// Refuses the person's input while true: keys, paste, dictation and the
    /// emoji palette, and input-method composition. A bare Escape still
    /// passes, so a running turn can always be interrupted. Text written in
    /// code (`send`) is not the person's and is unaffected.
    ///
    /// Gated here, at the view's own entry points, rather than in a key
    /// monitor: a monitor runs ahead of menu key equivalents, and dictation,
    /// the emoji palette and Edit ▸ Paste never pass through one.
    var isUserInputLocked = false {
        didSet {
            guard isUserInputLocked != oldValue else { return }
            if isUserInputLocked {
                mouseReportingBeforeLock = allowMouseReporting
                allowMouseReporting = false
                // A composition left open across the lock would commit its
                // text the moment the lock lifts.
                inputContext?.discardMarkedText()
                unmarkText()
            } else {
                allowMouseReporting = mouseReportingBeforeLock
            }
        }
    }

    private var mouseReportingBeforeLock = true

    /// Drops any key press that sends an Escape byte within
    /// `doubleEscapeWindow` of the last one let through, every held-down
    /// repeat, and Option-Escape, so the person's keyboard cannot produce the
    /// double press that opens Claude Code's rewind picker. Escapes written in
    /// code are not counted. Applies whether or not input is locked.
    var blocksDoubleEscape = false

    var doubleEscapeWindow = GalacticSwiftTermView.defaultDoubleEscapeWindow

    /// MEASURED (Claude Code 2.1.330): a second Escape opened rewind at 790 ms
    /// and never at 800 ms. A full second is a margin chosen above that edge.
    static let defaultDoubleEscapeWindow: TimeInterval = 1.0

    /// When the last Escape-sending press was let through, on the event clock.
    private var lastAdmittedEscape: TimeInterval?

    /// Whether a key press reaches the terminal at all, recording an admitted
    /// Escape against the double-Escape window.
    func admitsKeyDown(_ event: NSEvent) -> Bool {
        guard wouldAdmitKeyDown(event) else { return false }
        if blocksDoubleEscape, Self.sendsEscape(event) {
            lastAdmittedEscape = event.timestamp
        }
        return true
    }

    /// The same decision as `admitsKeyDown`, recording nothing. The host's key
    /// monitor runs before the view takes the key and asks this first, so it
    /// never records an interrupt for an Escape the view is about to drop.
    func wouldAdmitKeyDown(_ event: NSEvent) -> Bool {
        if isUserInputLocked && !TurnInterrupt.isBareEscape(event) {
            return false
        }
        guard blocksDoubleEscape, Self.sendsEscape(event) else { return true }
        if event.isARepeat || sendsTwoEscapes(event) { return false }
        if let last = lastAdmittedEscape,
           event.timestamp - last < doubleEscapeWindow {
            return false
        }
        return true
    }

    /// The Escape key with any modifiers, and Control-[, which a terminal
    /// sends as the same byte.
    static func sendsEscape(_ event: NSEvent) -> Bool {
        if event.keyCode == Keystroke.Key.esc { return true }
        return event.modifierFlags.contains(.control)
            && event.charactersIgnoringModifiers == "["
    }

    /// Option-Escape with Option as Meta: the engine writes an Escape ahead of
    /// the key's own, so one press is already a double Escape.
    private func sendsTwoEscapes(_ event: NSEvent) -> Bool {
        optionAsMetaKey
            && event.keyCode == Keystroke.Key.esc
            && event.modifierFlags.contains(.option)
    }

    /// Motion reports ignore `allowMouseReporting` in the engine, so a locked
    /// view skips them here. Hover link tracking pauses with them, and only
    /// while the child has asked for motion.
    public override func mouseMoved(with event: NSEvent) {
        if isUserInputLocked, terminal?.mouseMode.sendMotionEvent() == true {
            return
        }
        super.mouseMoved(with: event)
    }

    public override func insertText(
        _ string: Any, replacementRange: NSRange
    ) {
        guard !isUserInputLocked else { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    public override func setMarkedText(
        _ string: Any, selectedRange: NSRange, replacementRange: NSRange
    ) {
        guard !isUserInputLocked else { return }
        super.setMarkedText(
            string, selectedRange: selectedRange,
            replacementRange: replacementRange)
    }

}

