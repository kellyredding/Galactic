import AppKit
import Combine
import SwiftTerm

/// Resolve a Galaxy font-family setting to a concrete `NSFont`
/// at the given point size. SF Mono resolves via the system
/// monospaced API (`.medium` weight matches Terminal.app's
/// rendering more closely than `.regular`, which Apple maps
/// to an unexpectedly light weight for SF Mono). Everything
/// else resolves via `NSFont(name:size:)` with a monospaced
/// fallback, so an invalid family name yields a usable
/// terminal font instead of a system default proportional
/// font. Free function rather than a backend method so
/// pane-side consumers (Session, ShellTerminalPane) can apply
/// per-pane font-size overrides without naming a concrete
/// backend type.
public func resolveTerminalFont(
    family: String, size: CGFloat
) -> NSFont {
    if family == "SF Mono" {
        return NSFont.monospacedSystemFont(
            ofSize: size, weight: .medium
        )
    }
    return NSFont(name: family, size: size)
        ?? NSFont.monospacedSystemFont(
            ofSize: size, weight: .regular
        )
}

/// `TerminalBackend` implementation backed by Galaxy's
/// `GalacticSwiftTermView` — a `LocalProcessTerminalView`
/// subclass that intercepts scroll events, suppresses the
/// default bell NSBeep, and exposes focus-event quenching.
///
/// Every pane in both applications reaches the SwiftTerm
/// engine through this backend, constructed by
/// `TerminalBackendFactory.make`. Nothing names
/// `GalacticSwiftTermView` from outside this package.
final class SwiftTermBackend: NSObject, TerminalBackend,
    LocalProcessTerminalViewDelegate {

    private let terminalView: GalacticSwiftTermView

    var view: NSView { terminalView }
    var onProcessTerminated: ((Int32) -> Void)?

    /// Set once we've notified our owner that the child
    /// exited. Either SwiftTerm's natural delegate path or
    /// our explicit-terminate failsafe will reach
    /// `fireProcessTerminatedOnce`; whichever wins, the
    /// other becomes a no-op.
    private var hasFiredProcessTerminated = false

    var onScrollUp: ((NSEvent) -> Bool)? {
        get { terminalView.onScrollUp }
        set { terminalView.onScrollUp = newValue }
    }

    var hasScrollbackContent: Bool {
        terminalView.terminal.displayBuffer.yBase > 0
    }

    var viewportRow: Int {
        terminalView.terminal.displayBuffer.yDisp
    }

    func clearSelection() {
        terminalView.selection.selectNone()
    }

    var font: NSFont { terminalView.font }

    var cellHeight: CGFloat {
        // SwiftTerm computes cellDimension lazily on first layout, so it is nil
        // until the surface has been through one. That is reachable rather than
        // theoretical: opening find on a pane that has been made first
        // responder but not yet laid out reaches here through the scrollback
        // factory, and a trap there would take the application down over a
        // metric with a perfectly good answer.
        if let dimension = terminalView.cellDimension {
            return dimension.height
        }
        // The line height of the font SwiftTerm derives the cell from, which is
        // the same number to within rounding rather than an invented one.
        let font = terminalView.font
        return ceil(font.ascender - font.descender + font.leading)
    }

    func redraw() {
        terminalView.setNeedsDisplay(terminalView.bounds)
    }

    func snapViewportToBottom() {
        // Both return-to-bottom paths — this scrollback-overlay return and
        // the scroll-wheel reach-bottom snap — funnel through the view's
        // snapToLiveBottom so they scroll and re-show the caret identically.
        terminalView.snapToLiveBottom()
    }

    func reassertFollowIfIntended() {
        terminalView.reassertFollowIfIntended()
    }

    /// Forward to the subclass's stored property so
    /// `bell(source:)` can fire it directly without a
    /// backend back-reference. Mirrors `onScrollUp`.
    var onBell: (() -> Void)? {
        get { terminalView.onBell }
        set { terminalView.onBell = newValue }
    }

    /// Subscription to `TerminalDisplayThrottle.shared`
    /// that mediates between the chrome-driven throttle
    /// signal and the view's invalidation behavior. Lives
    /// on the backend (rather than inside the view) so
    /// `GalacticSwiftTermView` doesn't need to know that the
    /// throttle, SidebarPreferences, or Combine exist —
    /// the view exposes a backend-agnostic `displayPaused`
    /// flag, and this subscription is what flips it. A
    /// second backend would carry an analogous subscription
    /// in its own init, translating `$isPaused` into whatever
    /// its rendering layer supports.
    private var displayThrottleCancellable: AnyCancellable?

    init(frame: NSRect) {
        self.terminalView = GalacticSwiftTermView(frame: frame)
        super.init()
        // Conform to LPTV directly — process-lifecycle
        // callbacks land on `processTerminated(source:exitCode:)`
        // below.
        self.terminalView.processDelegate = self
        observeDisplayThrottle()
    }

    /// Mirror `TerminalDisplayThrottle.shared.isPaused`
    /// into the view's `displayPaused` flag, and on the
    /// trailing edge (paused → resumed) fire a single
    /// catch-up redraw covering the full bounds. Because
    /// the catch-up runs *after* `displayPaused` flips
    /// false, the override in `GalacticSwiftTermView`
    /// forwards that single `setNeedsDisplay` to super,
    /// rendering whatever buffer changes accumulated
    /// during the pause.
    private func observeDisplayThrottle() {
        displayThrottleCancellable =
            TerminalDisplayThrottle.shared.$isPaused
                .receive(on: DispatchQueue.main)
                .sink { [weak self] paused in
                    guard let self = self else { return }
                    self.terminalView.displayPaused = paused
                    if !paused {
                        // Catch-up redraw covers any cell
                        // changes that accumulated while
                        // the override was suppressing
                        // setNeedsDisplay calls.
                        self.terminalView.setNeedsDisplay(
                            self.terminalView.bounds
                        )
                    }
                }
    }

    // MARK: - Process

    func startProcess(
        executable: String,
        args: [String],
        environment: [String],
        execName: String,
        currentDirectory: String
    ) {
        // Forget the last child's output before the next one starts, so
        // readiness answers for the process about to run rather than for the
        // terminal it inherits.
        terminalView.beginProcessLifecycle()
        terminalView.startProcess(
            executable: executable,
            args: args,
            environment: environment,
            execName: execName,
            currentDirectory: currentDirectory
        )
    }

    /// Terminate the running subprocess with internal
    /// escalation. The caller passes the *first* signal to
    /// send; the backend handles bounded escalation if the
    /// process doesn't exit:
    ///
    /// - `SIGHUP`  → escalate to `SIGTERM` after 0.5s, then
    ///   `SIGKILL` after 1.0s.
    /// - `SIGTERM` → escalate to `SIGKILL` after 0.5s.
    /// - Any other signal: send once, no escalation.
    ///
    /// Every signal goes to the child's whole process group
    /// (see `ProcessTreeSignal`), so the processes it started
    /// go with it. The escalation holds only the group, not
    /// this backend, so a host releasing the backend does
    /// not end it; each step is a no-op once nothing in the
    /// group is left. We bypass
    /// SwiftTerm's `terminate()` (which hard-codes SIGTERM)
    /// and send the signals ourselves via
    /// `terminalView.process.shellPid` so the caller's
    /// initial-signal choice is honored exactly.
    ///
    /// SwiftTerm's exit-detection — `DispatchSourceProcess`
    /// on the forkpty path, the `await Subprocess.run`
    /// continuation on the Subprocess path — does not
    /// reliably fire after an explicit kill. The downstream
    /// chain (`onProcessTerminated` → `ShellTerminalPane` →
    /// `SplitState.closeShell`) hangs on the missed callback,
    /// so the pane stays visible after Cmd+W even though the
    /// kill went through. We schedule a guaranteed delegate
    /// fire after a short grace period; SwiftTerm's natural
    /// path dedupes via `fireProcessTerminatedOnce` if it
    /// wins the race.
    func terminateProcess(signal: Int32) {
        let pid = terminalView.process.shellPid
        guard pid > 0 else {
            NSLog(
                "SwiftTermBackend: no shellPid to terminate"
            )
            return
        }

        let group = ProcessTreeSignal.group(of: pid)

        // Initial signal — caller's choice.
        ProcessTreeSignal.send(signal, to: pid, group: group)

        let steps = ProcessTreeSignal.escalation(after: signal)
        if let group {
            ProcessTreeSignal.escalate(group: group, steps: steps)
        } else {
            // Once this backend lets go, nothing vouches that a
            // bare pid still names the process it started.
            for step in steps {
                DispatchQueue.global(qos: .userInitiated)
                    .asyncAfter(deadline: .now() + step.delay) {
                        [weak self] in
                        guard self != nil,
                              kill(pid, 0) == 0 else { return }
                        kill(pid, step.signal)
                    }
            }
        }

        // Failsafe: ensure processTerminated fires even if
        // SwiftTerm's natural exit-detection misses.
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.3
        ) { [weak self] in
            self?.fireProcessTerminatedOnce(exitCode: 0)
        }
    }

    var currentDirectory: URL? {
        guard terminalView.process.running else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard
            proc_pidinfo(
                terminalView.process.shellPid, PROC_PIDVNODEPATHINFO, 0, &info, size
            ) == size
        else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        // A deleted folder is still reported under its old path.
        return FileManager.default.fileExists(atPath: path)
            ? URL(fileURLWithPath: path) : nil
    }

    // MARK: - IO

    func send(bytes: [UInt8]) {
        terminalView.send(bytes)
    }

    var hasReceivedOutput: Bool {
        terminalView.hasReceivedOutput
    }

    var hasVisibleContent: Bool {
        // Nil while the view is being torn down. Answering false there is
        // correct rather than merely safe: a terminal that is going away is
        // not one anything should be typed into.
        guard let terminal = terminalView.terminal else { return false }
        let buffer = terminal.buffer

        // Anchored at the screen (`yBase`) rather than at the scroll position.
        // `Terminal.getLine(row:)` resolves against `yDisp`, which follows the
        // user's scrollback — and a host that clears the screen before a
        // restart typically sends ESC[2J alone, keeping scroll history on
        // purpose. A yDisp-anchored scan then reads that preserved history and
        // reports content while the screen itself is still blank.
        //
        // Read in place and stop at the first hit. `captureScrollbackSnapshot`
        // answers the same question, but deep-copies the whole buffer to do
        // it, which is far too heavy to run on a poll interval.
        for row in 0..<terminal.rows {
            let index = buffer.yBase + row
            guard index >= 0, index < buffer.lines.count else { continue }
            let line = buffer.lines[index]
            for col in 0..<terminal.cols {
                let code = line[col].code
                // Unwritten cells read as 0; an erased screen fills with
                // spaces. Everything else counts as something drawn.
                if code != 0, code != 32 { return true }
            }
        }
        return false
    }

    var isKittyKeyboardActive: Bool {
        // Set by the child pushing flags with `CSI > flags u`, cleared when it
        // pops them. Empty means the engine is still encoding — and decoding —
        // keys the legacy way.
        !terminalView.terminal.keyboardEnhancementFlags.isEmpty
    }

    func send(text: String, asPaste: Bool) {
        if asPaste, terminalView.terminal.bracketedPasteMode {
            terminalView.send(
                Array(EscapeSequences.bracketedPasteStart)
            )
            terminalView.send(txt: text)
            terminalView.send(
                Array(EscapeSequences.bracketedPasteEnd)
            )
        } else {
            terminalView.send(txt: text)
        }
    }

    /// Write the text, then report once it has all reached the child.
    ///
    /// The bytes still go through the view rather than straight to the
    /// process, because the view does more than forward them — the caret is
    /// brought back into view on the way past — and a write that skipped it
    /// would be a different write.
    ///
    /// Completion is a **zero-byte send queued behind the payload**. The
    /// process serializes its writes, so a send issued after the text is
    /// dequeued after it, and an empty one completes as soon as it is reached
    /// — which is exactly the moment the text before it finished. Asking the
    /// question this way keeps the reporting to one place rather than
    /// threading a callback through every layer between here and the pty.
    func send(
        text: String, asPaste: Bool, completion: @escaping (Bool) -> Void
    ) {
        send(text: text, asPaste: asPaste)
        guard let process = terminalView.process else {
            completion(false)
            return
        }
        process.send(data: ArraySlice<UInt8>(), completion: completion)
    }

    // MARK: - Buffer / appearance

    func changeHistorySize(_ lines: Int) {
        terminalView.terminal.changeHistorySize(lines)
    }

    func installColors(_ palette: [TerminalPaletteColor]) {
        let swiftTermPalette = palette.map {
            SwiftTerm.Color(
                red: $0.red, green: $0.green, blue: $0.blue
            )
        }
        terminalView.installColors(swiftTermPalette)
    }

    func setForegroundColor(_ color: NSColor) {
        terminalView.nativeForegroundColor = color
    }

    func setBackgroundColor(_ color: NSColor) {
        terminalView.nativeBackgroundColor = color
    }

    func setBoldForegroundColor(_ color: NSColor) {
        terminalView.galacticBoldForegroundColor = color
    }

    func applySettings(
        _ settings: GalacticConfiguration, fontSize: CGFloat
    ) {
        // Theme.
        let theme = TerminalColorTheme.theme(
            named: settings.terminalColorThemeName
        )
        setForegroundColor(theme.foregroundColor)
        setBackgroundColor(theme.backgroundColorValue)
        setBoldForegroundColor(theme.boldForegroundColor)
        installColors(theme.terminalPalette)

        // Font: the family from settings, the size from the caller. The
        // configured default is the size a surface *starts* at, not the size it
        // currently is, so applying it here would undo whatever zoom this
        // surface holds.
        setFont(
            resolveTerminalFont(
                family: settings.terminalFontFamily,
                size: fontSize
            )
        )

        // Scrollback.
        changeHistorySize(settings.terminalScrollbackLines)

        // NOTE: cursor styling is intentionally NOT applied
        // here. `terminalCursorStyle` / `terminalCursorBlink`
        // reach the engine through `applyCursor`, which every
        // pane calls directly — the session controllers at
        // setup and on each settings change, and
        // `BackendBackedPane` for shell panes, each behind its
        // own deduplication. Pushing them from here as well
        // would apply the same pair twice per change, and the
        // cursor-style delegate hook touches caret view state
        // on every application.
    }

    var suppressFocusEvents: Bool {
        get { terminalView.suppressFocusEvents }
        set { terminalView.suppressFocusEvents = newValue }
    }

    var isUserInputLocked: Bool {
        get { terminalView.isUserInputLocked }
        set { terminalView.isUserInputLocked = newValue }
    }

    var blocksDoubleEscape: Bool {
        get { terminalView.blocksDoubleEscape }
        set { terminalView.blocksDoubleEscape = newValue }
    }

    func feed(text: String) {
        terminalView.feed(text: text)
    }

    /// Install `font`, unless it is already installed.
    ///
    /// The guard is not an optimisation. The engine's font setter rebuilds its
    /// font set, recomputes cell dimensions, resizes, forces a redraw — and
    /// clears the selection, unconditionally. The resize itself is guarded
    /// downstream and costs nothing when the geometry is unchanged, but the
    /// selection is not: assigning the font a surface already has silently
    /// throws away whatever the user had selected.
    ///
    /// Callers re-apply the font on every settings change, so without this
    /// guard, changing any unrelated preference dropped the selection in every
    /// terminal on screen.
    func setFont(_ font: NSFont) {
        guard terminalView.font != font else { return }
        terminalView.font = font
    }

    func applyCursor(
        style: ShellCursorStyle, blink: Bool
    ) {
        // Setting via `terminal.setCursorStyle` fires the
        // delegate hook which updates the caret's shape and
        // rebuilds the blink animation on the CALayer opacity
        // keypath. That hook is the ONLY thing that builds the
        // animation, and the setter skips it when the requested
        // style already equals the current one — so applying the
        // style the engine already holds is a silent no-op. A
        // caret is also born without an animation, because its
        // initializer assigns the style directly and property
        // observers do not run during initialization. Together
        // those mean a configured style that happens to match the
        // engine default would never establish its animation at
        // all, leaving a caret that renders correctly but never
        // blinks.
        //
        // Passing the opposite blink first guarantees the second
        // call lands as a real change: for a given shape the
        // blinking and steady variants are always distinct cases,
        // so whichever the engine currently holds, the pair ends
        // with the wanted style freshly assigned. Both calls run
        // in one runloop turn, so nothing is drawn in between and
        // the intermediate state is never visible.
        terminalView.terminal.setCursorStyle(
            Self.cursorStyle(style, blink: !blink)
        )
        terminalView.terminal.setCursorStyle(
            Self.cursorStyle(style, blink: blink)
        )
    }

    /// Collapse Galactic's two orthogonal cursor toggles into
    /// SwiftTerm's 6-case `CursorStyle`, which fuses shape and
    /// blink into a single value.
    private static func cursorStyle(
        _ style: ShellCursorStyle, blink: Bool
    ) -> SwiftTerm.CursorStyle {
        switch (style, blink) {
        case (.block, true):        return .blinkBlock
        case (.block, false):       return .steadyBlock
        case (.underline, true):    return .blinkUnderline
        case (.underline, false):   return .steadyUnderline
        case (.verticalBar, true):  return .blinkBar
        case (.verticalBar, false): return .steadyBar
        }
    }

    func setCaretHidden(_ hidden: Bool) {
        // Record the app's intent on the view and let it fold in
        // scroll-based suppression; the view re-derives caretView.isHidden
        // from both the app intent and the current scroll position.
        terminalView.appCaretHidden = hidden
        terminalView.refreshCaretVisibility()
    }

    func captureScrollbackSnapshot() -> ScrollbackSnapshot? {
        // SwiftTerm's `snapshotBuffer(_:)` is non-optional —
        // it deep-copies whatever buffer is handed in. The
        // protocol return type stays optional so future
        // backends (or pane-teardown races) can still bow
        // out cleanly.
        let buffer = terminalView.terminal.snapshotBuffer(
            terminalView.terminal.buffer
        )
        return SwiftTermScrollbackSnapshot(
            buffer: buffer,
            terminal: terminalView.terminal
        )
    }

    // MARK: - Focus

    func focus() {
        terminalView.window?.makeFirstResponder(terminalView)
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func processTerminated(
        source: TerminalView,
        exitCode: Int32?
    ) {
        fireProcessTerminatedOnce(exitCode: exitCode ?? 0)
    }

    /// Idempotent delegate fire. Either SwiftTerm's natural
    /// `processTerminated` delegate or the
    /// `terminateProcess` failsafe reaches here; the second
    /// caller is a no-op.
    private func fireProcessTerminatedOnce(
        exitCode: Int32
    ) {
        guard !hasFiredProcessTerminated else { return }
        hasFiredProcessTerminated = true
        onProcessTerminated?(exitCode)
    }

    func sizeChanged(
        source: LocalProcessTerminalView,
        newCols: Int,
        newRows: Int
    ) {
        // No-op — SwiftTerm reflows internally.
    }

    func setTerminalTitle(
        source: LocalProcessTerminalView,
        title: String
    ) {
        // No-op — Shell pane doesn't display a title.
    }

    func hostCurrentDirectoryUpdate(
        source: TerminalView,
        directory: String?
    ) {
        // No-op — Shell pane doesn't track cwd.
    }
}

/// `ScrollbackSnapshot` impl over a SwiftTerm `Buffer +
/// Terminal` pair. Captures both at construction so the
/// underlying state is frozen — even if the live terminal
/// moves on, the snapshot keeps yielding the same captured
/// cells.
///
/// `Terminal` is captured because cell iteration needs
/// `terminal.getCharacter(for:)` for extended grapheme
/// lookup (CharData.code values >= maxRune). Both the buffer
/// and terminal references are kept private — chrome
/// consumers see only the engine-agnostic `ScrollbackCell`
/// stream yielded through `enumerateCells(line:visit:)`,
/// without any reach-through into SwiftTerm types.
final class SwiftTermScrollbackSnapshot: ScrollbackSnapshot {
    private let buffer: Buffer
    private let terminal: Terminal

    let cols: Int
    let yDisp: Int

    var lineCount: Int { buffer.lines.count }

    init(buffer: Buffer, terminal: Terminal) {
        self.buffer = buffer
        self.terminal = terminal
        self.cols = buffer.cols
        self.yDisp = buffer.yDisp
    }

    func enumerateCells(
        line lineIndex: Int,
        visit: (ScrollbackCell) -> Void
    ) {
        guard lineIndex >= 0, lineIndex < buffer.lines.count else {
            return
        }
        let line = buffer.lines[lineIndex]
        let cellCount = min(cols, line.count)
        for col in 0..<cellCount {
            let cell = line[col]
            visit(Self.convert(cell: cell, terminal: terminal))
        }
    }

    /// Convert one SwiftTerm `CharData` cell into the engine-
    /// agnostic `ScrollbackCell` representation. Resolves
    /// extended grapheme clusters via the captured terminal
    /// and translates SwiftTerm's `Attribute` shape into
    /// `ScrollbackColor` + `ScrollbackAttributes`.
    private static func convert(
        cell: CharData, terminal: Terminal
    ) -> ScrollbackCell {
        // Character resolution. Null cells become a single
        // space; in-range codepoints become the corresponding
        // Unicode scalar; out-of-range codes are extended
        // grapheme clusters fetched from the terminal.
        let character: String
        if cell.code == 0 && cell.width == 1 {
            character = " "
        } else if cell.code < Int32(CharData.maxRune) {
            if let scalar = Unicode.Scalar(UInt32(cell.code)) {
                character = String(Character(scalar))
            } else {
                character = " "
            }
        } else {
            character = String(terminal.getCharacter(for: cell))
        }

        let attr = cell.attribute
        let style = ScrollbackCellStyle(
            foreground: convert(color: attr.fg),
            background: convert(color: attr.bg),
            attributes: convert(style: attr.style)
        )
        return ScrollbackCell(
            character: character,
            columnWidth: Int(cell.width),
            style: style
        )
    }

    private static func convert(
        color: Attribute.Color
    ) -> ScrollbackColor {
        switch color {
        case .defaultColor:
            return .defaultColor
        case .defaultInvertedColor:
            return .defaultInvertedColor
        case .ansi256(let code):
            return .ansi256(code)
        case .trueColor(let r, let g, let b):
            return .trueColor(red: r, green: g, blue: b)
        }
    }

    private static func convert(
        style: CharacterStyle
    ) -> ScrollbackAttributes {
        var out: ScrollbackAttributes = []
        if style.contains(.bold)       { out.insert(.bold) }
        if style.contains(.italic)     { out.insert(.italic) }
        if style.contains(.underline)  { out.insert(.underline) }
        if style.contains(.inverse)    { out.insert(.inverse) }
        if style.contains(.dim)        { out.insert(.dim) }
        if style.contains(.invisible)  { out.insert(.invisible) }
        if style.contains(.crossedOut) { out.insert(.crossedOut) }
        if style.contains(.blink)      { out.insert(.blink) }
        return out
    }
}
