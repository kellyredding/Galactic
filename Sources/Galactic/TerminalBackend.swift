import AppKit

/// Abstraction over the PTY + terminal rendering library.
/// Implementations wrap a concrete library — SwiftTerm via
/// `SwiftTermBackend` is the only one today. Callers address
/// this protocol, not the library directly.
///
/// The surface serves every pane kind in both applications
/// and has grown accordingly. It is still deliberately not
/// exhaustive: buffer inspection beyond
/// `captureScrollbackSnapshot()` (like `getLine`, mouse-mode
/// queries) stays off the protocol, because each addition is
/// something a second engine would have to answer for.
/// Extend only when a concrete use appears.
///
/// ## Auto-follow invariants
///
/// Three invariants any conforming backend must uphold so
/// that "viewport stays stuck to the bottom while output
/// streams" works consistently across the chrome:
///
/// 1. **Bottom-stick across size changes.** When the
///    viewport is at the bottom and no user scroll has
///    intervened, the implementation must keep the viewport
///    at the bottom across pixel-size changes (sidebar drag,
///    window resize, font size change). Column changes
///    recompute wrapped lines and can leave the viewport
///    short of the new bottom even without any user intent
///    to scroll up — the resize path is responsible for
///    re-pinning to the bottom.
///
/// 2. **Selection freezes the viewport.** While the user has
///    an active text selection, output must NOT auto-follow.
///    New lines extend the buffer, but the viewport stays
///    anchored so the selected region keeps pointing at the
///    same cells. On selection clear, the implementation
///    restores the viewport's pre-selection intent rather than
///    judging only by where it sits at clear time:
///    - If the selection began while the viewport was
///      following the live tail AND the user did not scroll
///      during the selection, re-pin to the bottom and resume
///      auto-follow. Any gap that opened is output that
///      drifted past while the freeze held the viewport in
///      place — not a user choice to leave the tail — so the
///      viewport returns to where it was headed.
///    - Otherwise (the selection began in scrollback, or the
///      user scrolled during it), leave the viewport exactly
///      where it ended; the user expressed a position and it
///      is honored.
///    The distinguishing signal is whether the user moved the
///    viewport during the selection, not its position at clear
///    time — output drift alone must not strand a follower
///    above the tail.
///
/// 3. **Inertia must not disengage follow at the bottom.**
///    Inertial (momentum) scroll deltas must never knock the
///    viewport off the live tail. Two cases: a downward
///    gesture that reaches the bottom mid-gesture (hold the
///    viewport there and ignore the rest of the gesture,
///    rebound included), and an orphaned momentum tail that
///    arrives while the viewport is already resting at the
///    bottom and following. In both, a tail-end upward delta
///    would otherwise nudge the viewport off by a row or two —
///    the user sees themselves at the bottom but auto-follow
///    has silently disengaged and new output streams in below
///    the visible region. Deliberate scrolls are unaffected: a
///    real scroll moves the viewport during its active,
///    finger-down phase before any momentum begins.
///
/// SwiftTerm implementation:
/// - Invariants 1 and 2 are satisfied by the `Terminal`
///   class's `userScrolling` flag plus Galaxy vendor
///   patches in `processSizeChange`, `selectionChanged`,
///   and `feedPrepare`. The flag is true while a selection
///   is active or the user is in scrollback, false
///   otherwise; `Terminal.scroll()` only pins yDisp to
///   yBase on each appended line when the flag is false.
///   Invariant 2's selection-clear re-pin is layered on in
///   `GalacticSwiftTermView.selectionChanged`: it records
///   whether the viewport was following when the selection
///   began and whether `yDisp` moved during it, and on clear
///   snaps to the bottom when the only thing that opened a gap
///   was output drift.
/// - Invariant 3 is satisfied by a subclass-level latch in
///   `GalacticSwiftTermView.scrollWheel`. When a trackpad
///   gesture event moves `yDisp` downward to land at or
///   past `yBase`, the subclass snaps to the bottom, clears
///   `userScrolling`, and ignores all further events in the
///   same gesture (active continuation, momentum tail,
///   rebound) until the next `phase == .began`. The
///   downward-motion qualifier is essential — without it,
///   an at-bottom user starting a scroll-up gesture would
///   re-trigger the lock on every sub-line event (where
///   `yDisp` is at `yBase` but did not move) and become
///   unable to enter scrollback. Mouse wheel and knob drag
///   do not need this defense — wheel clicks are discrete
///   with no inertia, and `NSScroller` clamps `doubleValue`
///   at `1.0` so vendor `scroll(toPosition: 1.0)` lands
///   `yDisp` exactly at `yBase` and the `atBottom`
///   post-block in `scrollTo` clears `userScrolling`.
///   The resting-at-bottom case is covered separately: a
///   momentum-phase event arriving while `!userScrolling`
///   and `yDisp >= yBase` is dropped before the vendor
///   scroll path runs, since an orphaned inertial tail at
///   the live tail is never a deliberate scroll.
///
/// A second backend may use different internal mechanisms,
/// but the observable behaviour must match this exactly.
public protocol TerminalBackend: AnyObject {
    /// The terminal surface as an NSView.
    var view: NSView { get }

    /// Launch a subprocess under the PTY.
    func startProcess(
        executable: String,
        args: [String],
        environment: [String],
        execName: String,
        currentDirectory: String
    )

    /// Terminate the running subprocess.
    ///
    /// - Parameter signal: POSIX signal number
    ///   (e.g., `SIGTERM`=15, `SIGKILL`=9).
    ///
    /// Implementations may fall back to a terse terminate
    /// if the underlying library doesn't expose signal-
    /// level control. See `SwiftTermBackend.terminateProcess`
    /// for the current caveat.
    func terminateProcess(signal: Int32)

    /// The folder the child is in now; nil when none is running or it is gone.
    ///
    /// Asked of the system, so a shell needs no setup to be followed.
    var currentDirectory: URL? { get }

    /// Send bytes to the PTY.
    func send(bytes: [UInt8])

    /// Whether the child process has enabled the kitty keyboard protocol.
    ///
    /// Applications negotiate this after they start, so it is false for a
    /// window at the beginning of a pane's life. That window matters to anyone
    /// writing a CSI-u sequence directly to the PTY: before the protocol is on,
    /// such a sequence is not decoded as a key at all — it is discarded
    /// silently, with no error and no echo. A host that writes one anyway gets
    /// a keystroke that lands or vanishes depending on how quickly it moved
    /// after launch.
    var isKittyKeyboardActive: Bool { get }

    /// Whether the child has written a single byte since its process started.
    ///
    /// Deliberately weak, and paired with `hasVisibleContent` for that reason.
    /// A program's first bytes are terminal setup — switching to the alternate
    /// screen, hiding the cursor, pushing the keyboard flags — emitted before
    /// it draws anything a user would recognise. So this goes true at very
    /// nearly the same instant `isKittyKeyboardActive` does, and answers only
    /// the narrow question of whether *this* child is alive.
    ///
    /// What it does answer, that nothing else here does, is freshness. It is
    /// cleared when a process starts, so it cannot be satisfied by the child
    /// that just died. Both other signals can: the keyboard flags are never
    /// taken back down once pushed, and the screen a restarted child inherits
    /// still holds the last one's output.
    var hasReceivedOutput: Bool { get }

    /// Whether the screen holds a single non-blank cell.
    ///
    /// The screen, emphatically, and not the scrollback above it or whatever
    /// the view happens to be scrolled to. A host that clears before a restart
    /// generally erases the screen while keeping scroll history deliberately,
    /// so those two regions disagree at exactly the moment this is asked:
    /// history is full, screen is blank. An implementation that reads the wrong
    /// one reports drawn against a screen the child has not touched.
    ///
    /// Read what this says literally and do not promote it. It answers whether
    /// *something* has been drawn — not whether an input layer exists, and not
    /// whether that something came from the child. Measured against Claude
    /// Code launched through a wrapper, this is already true before Claude Code
    /// starts, satisfied by the launcher's own one-line banner. A restarted
    /// child inheriting a screen satisfies it too.
    ///
    /// Neither this nor `hasReceivedOutput` is evidence a prompt can be typed
    /// at. Nothing observable from out here is; confirmation that a prompt was
    /// taken comes from the agent, via `SubmitVerification`.
    var hasVisibleContent: Bool { get }

    /// Send text to the PTY (UTF-8 encoded). When `asPaste` is
    /// true and the terminal has bracketed-paste-mode enabled,
    /// the implementation wraps the text in `ESC[200~` …
    /// `ESC[201~` so the remote process can distinguish a paste
    /// from typed input. When bracketed-paste-mode is disabled,
    /// `asPaste` has no effect and the text is sent verbatim.
    func send(text: String, asPaste: Bool)

    /// Send text, reporting when every byte has reached the child.
    ///
    /// Required rather than defaulted, and that is the point: a default that
    /// reported completion the moment it had handed the bytes over is exactly
    /// the answer that made a prompt arrive in two pieces, and it would be
    /// silently inherited by any backend that did not think about it.
    ///
    /// The report is what a caller needs before writing a keystroke that
    /// depends on the text being there — a submit, above all. **No delay can
    /// stand in for it.** A pty in raw mode was measured to take about 1022
    /// bytes at a time, so a composed prompt of any size needs several rounds
    /// against a child that is busy, and how long those take is a fact about
    /// what the child is doing rather than about the text. A prompt written
    /// while an agent worked had its submit pressed after 100 ms flat, which
    /// sent the part that had landed and left the rest to arrive afterwards,
    /// on its own, into whatever was on screen by then.
    ///
    /// `completion` reports `false` when the bytes did not all get there. A
    /// caller must not submit then: a fragment submitted is worse than
    /// nothing, because it reads as a whole instruction.
    ///
    /// Delivered on the main queue.
    func send(
        text: String, asPaste: Bool, completion: @escaping (Bool) -> Void)

    /// Adjust scrollback history size at runtime.
    func changeHistorySize(_ lines: Int)

    /// Install a 16-color ANSI palette. Implementations convert
    /// `TerminalPaletteColor` to the backend's native color
    /// representation at the boundary.
    func installColors(_ palette: [TerminalPaletteColor])

    /// Set foreground / background colors.
    func setForegroundColor(_ color: NSColor)
    func setBackgroundColor(_ color: NSColor)

    /// Set the bold-rendering foreground color (the effective
    /// foreground for cells with the SGR bold attribute set).
    /// Wraps the fork-patched `galacticBoldForegroundColor` on
    /// the SwiftTerm side; a second backend is expected to
    /// expose a config knob with equivalent semantics.
    func setBoldForegroundColor(_ color: NSColor)

    /// Apply the host app's terminal configuration to the
    /// backend. Reads through the `GalacticConfiguration`
    /// protocol so the engine bridge does not bind to any
    /// specific settings-storage type. Galaxy's `AppSettings`
    /// conforms directly (empty extension); other host apps
    /// can conform their own settings type or build an adapter.
    /// Translates the protocol values into the backend's native
    /// config shape — for SwiftTerm that's per-property writes
    /// (font, palette, scrollback, etc.); an engine taking a
    /// whole config at once would translate here instead.
    ///
    /// Idempotent and incremental: callers can fire on every
    /// settings change; the backend is responsible for
    /// skipping no-ops where it cares about that.
    ///
    /// `fontSize` is the *caller's* size, not the configured
    /// default, and is required rather than read from the
    /// settings for a reason worth stating. Font size is
    /// per-surface — two panes of one split zoom
    /// independently — so a backend applying the configured
    /// default would be applying a size its own pane may have
    /// moved away from. It used to do exactly that, leaving
    /// every caller to re-apply its real size immediately
    /// afterwards, and a caller that forgot silently snapped to
    /// the default. Worse, the pair of applications changed the
    /// cell geometry twice, and a full-screen program on the
    /// other end of the PTY repaints on every geometry change —
    /// so a settings change nothing to do with fonts made the
    /// terminal flash. Taking the size as an argument means
    /// there is no wrong intermediate value to flash through,
    /// and no way to forget to supply the right one.
    func applySettings(
        _ settings: GalacticConfiguration, fontSize: CGFloat
    )

    /// When true, the next `becomeFirstResponder` /
    /// `resignFirstResponder` call suppresses focus-event
    /// escape sequences (mode 1004) to the PTY. Self-clears
    /// after each responder transition. Set during internal
    /// session switching to prevent TUIs (Claude Code, shell
    /// prompts that redraw on focus, etc.) from interpreting
    /// the spurious focus event as a semantic signal.
    var suppressFocusEvents: Bool { get set }

    /// Refuse the person's input while true: keys, paste, dictation,
    /// input-method composition, mouse button and motion reports, and
    /// modifier-key reports. A bare Escape still reaches the child, so a
    /// running agent can always be interrupted.
    ///
    /// Only the person's input. `send(text:asPaste:)`, `send(bytes:)` and
    /// everything built on them still write, which is what lets a host keep
    /// delivering its own prompts to a terminal nobody can type into.
    var isUserInputLocked: Bool { get set }

    /// Drop any press sending an Escape byte (Escape with any modifier, or
    /// Control-[) again before the child's double-Escape window closes, every
    /// held-down repeat, and Option-Escape, so the person's keyboard cannot
    /// produce the double press Claude Code opens its rewind picker on.
    /// Escapes written with `send` are not counted. Independent of
    /// `isUserInputLocked`.
    var blocksDoubleEscape: Bool { get set }

    /// Inject text into the terminal as if it had arrived
    /// from the PTY. Used for cleanup escape sequences during
    /// internal pane handoffs (e.g. mode-1004 disable, screen
    /// clear). Must NOT be used as a general-purpose IO path
    /// — `send(text:asPaste:)` is the correct channel for
    /// user-facing input.
    func feed(text: String)

    /// Set the terminal font.
    func setFont(_ font: NSFont)

    /// Apply cursor appearance. SwiftTerm's native
    /// `CursorStyle` enum fuses shape + blink into one
    /// value, so we pass both here and let the backend
    /// map to the 6-case combination.
    ///
    /// Every pane kind applies it, in both applications:
    /// the session controllers push it at setup and again
    /// on each settings change, and `BackendBackedPane`
    /// does the same for shell panes.
    func applyCursor(style: ShellCursorStyle, blink: Bool)

    /// Hide or show the engine's native text caret.
    ///
    /// Every call site passes false, both session panes
    /// included: the caret there *is* Claude's live prompt
    /// cursor, not a second one drawn over it. The
    /// parameter exists because suppression is still wanted
    /// transiently — `GalacticSwiftTermView` records this
    /// as the app's intent and layers scroll-position
    /// hiding on top of it, so the caret disappears while
    /// the user reads back and returns when the viewport
    /// re-pins to the live bottom.
    ///
    /// Each engine implements this against whatever its own
    /// caret is; SwiftTerm exposes `caretView.isHidden` on
    /// `MacTerminalView`.
    func setCaretHidden(_ hidden: Bool)

    /// Capture the current scrollback buffer. Returns an
    /// opaque `ScrollbackSnapshot` that freezes the buffer +
    /// terminal state at this moment, suitable for rendering
    /// now and re-rendering later (e.g. on theme/font change
    /// while the overlay is open). Returns nil if no buffer
    /// is available (pane teardown in progress, etc.).
    func captureScrollbackSnapshot() -> ScrollbackSnapshot?

    /// Make the terminal surface first responder.
    func focus()

    /// Called when the child process exits (success or
    /// otherwise). Exit code is SwiftTerm's best effort —
    /// nil becomes 0 for normalization.
    var onProcessTerminated: ((Int32) -> Void)? { get set }

    /// Called when the terminal parses a BEL byte.
    var onBell: (() -> Void)? { get set }

    /// Called on scroll-wheel-up. Return `true` to consume
    /// the event (e.g., entered scrollback), `false` to
    /// let normal scrolling proceed.
    var onScrollUp: ((NSEvent) -> Bool)? { get set }

    /// True when the scrollback buffer has any content
    /// above the current viewport (i.e. `yBase > 0`).
    /// Used by chrome to gate scrollback overlay creation
    /// — there's no point opening the overlay if there's
    /// nothing above to look at.
    var hasScrollbackContent: Bool { get }

    /// Current viewport top row inside the scrollback
    /// buffer (`yDisp`). Used as the initial scroll
    /// position when opening the scrollback overlay so
    /// the overlay opens at the user's current view
    /// rather than at the bottom.
    var viewportRow: Int { get }

    /// Clear any active text selection on the terminal
    /// surface. Called before opening the scrollback
    /// overlay so selection state doesn't bleed across
    /// the live → frozen transition.
    func clearSelection()

    /// Active font on the terminal surface. Consumers
    /// (e.g. the scrollback HTML renderer) read `fontName`
    /// and `pointSize` for CSS matching against the live
    /// cells.
    var font: NSFont { get }

    /// Pixel height of one terminal cell. Consumers use
    /// this for CSS line-height in the scrollback overlay
    /// so frozen cells align exactly with their live
    /// counterparts during the open animation. Force-
    /// unwrapped at the SwiftTerm boundary today
    /// (`cellDimension!`); backend impls own the
    /// optionality decision.
    var cellHeight: CGFloat { get }

    /// Force a paint of the entire terminal surface. Used
    /// to recover from cases where the surface stalled
    /// (e.g. window going inactive) — `setNeedsDisplay`
    /// is too coarse for the chrome to express via AppKit
    /// alone because the chrome doesn't own the surface.
    func redraw()

    /// Unconditionally snap the viewport to the bottom of
    /// the scrollback buffer (`yDisp = yBase`) and clear
    /// the `userScrolling` gate so subsequent output auto-
    /// follows. No threshold, no selection-active guard, no
    /// return value. Used by the scrollback overlay's
    /// `onReady` hook to scroll the live terminal
    /// underneath after the overlay has fully painted.
    func snapViewportToBottom()

    /// Re-assert live-bottom follow only if the user intends to be following
    /// (not parked in scrollback, no active selection — both reflected by the
    /// auto-follow `userScrolling` gate). A no-op when the user has scrolled
    /// away, so it never pulls a reader out of history; when following, it
    /// snaps the viewport back to the live bottom, correcting any drift. Meant
    /// to be fired by the host on focus-class events (tab / session / app
    /// refocus / pane switch) as a friendly re-pin — it reapplies the user's
    /// own intent and never touches the child process.
    func reassertFollowIfIntended()
}
