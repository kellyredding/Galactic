# Galactic

A host-agnostic terminal engine bridge for AppKit applications.
Provides a stable seam between a host app's UI chrome and a
concrete terminal emulator library, so the host addresses the
engine through small, well-defined protocols rather than binding
directly to any specific implementation.

## Status

v0.19.0. Began as an engine bridge and is now also the shared
substrate for the applications built on it: pane composition, the
scrollback surface, find, text-entry bindings, automated prompt
submission, reading files, and the colours a source document is
drawn in. The surface is correspondingly wider than it once was
and still evolving — pin it exactly, and expect breaking changes
in minor versions while the major version is zero.

## Requirements

- macOS 14+
- Swift tools 6.0 (language mode 5)

## Installation

Add Galactic as a Swift Package Manager dependency, pinned to a
released tag:

```swift
.package(
    url: "https://github.com/kellyredding/Galactic.git",
    exact: "0.19.0"
)
```

Then add it to a target:

```swift
.target(
    name: "YourApp",
    dependencies: [
        .product(name: "Galactic", package: "Galactic")
    ]
)
```

## Architecture

Galactic sits between an AppKit host app and a concrete terminal
emulator library:

```
┌────────────────────────────────────────────┐
│                Host App (chrome)           │
│   UI shell, overlays, settings, menus      │
└────────────────────┬───────────────────────┘
                     │ protocols
                     │ (TerminalBackend, ScrollbackSnapshot)
┌────────────────────┴───────────────────────┐
│                  Galactic                  │
│   • Engine interface (protocols)           │
│   • Engine-agnostic data types             │
│   • Concrete engine adapter (internal)     │
└────────────────────┬───────────────────────┘
                     │ vendor API
┌────────────────────┴───────────────────────┐
│                 SwiftTerm                  │
│   PTY lifecycle, terminal emulation        │
└────────────────────────────────────────────┘
```

The boundary separates two concerns:

- **Engine vs chrome.** The terminal emulator (PTY management,
  escape-sequence parsing, cell layout) lives below the seam; UI
  shell (overlays, menus, settings UI) lives above. Neither side
  reaches into the other's internals.
- **Engine implementation vs interface.** Chrome consumes only
  protocol types and engine-agnostic value types. The concrete
  engine is selected via a factory at construction time, leaving
  room to swap in a different emulator without churning chrome.

The same division governs everything that has arrived since. What
a host keeps is its own data and the decisions only it can make:
where content comes from, where annotations are stored, what a
document is called, which policy values it prefers. What lives
here is the mechanism — and enough of a seam that a host opting
out supplies a value rather than going without the code.

## Usage

### Constructing a backend

```swift
import Galactic

let backend = TerminalBackendFactory.make(
    engine: .swiftTerm,
    kind: .session,
    frame: NSRect(x: 0, y: 0, width: 800, height: 600)
)
```

### Applying host settings

The host's settings type conforms to `GalacticConfiguration`. If
the property names already match the protocol, the conformance
is empty; otherwise a small adapter maps host-domain names to
the protocol's terminal-domain names.

```swift
struct AppSettings: GalacticConfiguration {
    var terminalColorThemeName: String
    var terminalFontFamily: String
    var defaultTerminalFontSize: CGFloat
    var terminalScrollbackLines: Int
}

backend.applySettings(mySettings)
```

### Launching a shell

```swift
backend.startProcess(
    executable: "/bin/zsh",
    args: ["-l"],
    environment: ProcessInfo.processInfo.environment.map {
        "\($0)=\($1)"
    },
    execName: "zsh",
    currentDirectory: NSHomeDirectory()
)
```

### Capturing scrollback

The snapshot freezes buffer state at capture time. Chrome iterates
cells and renders them in whatever format it owns — HTML overlay,
attributed string, PDF export, etc. No engine types leak through.

```swift
if let snapshot = backend.captureScrollbackSnapshot() {
    for line in 0..<snapshot.lineCount {
        snapshot.enumerateCells(line: line) { cell in
            // chrome renders cell.character using cell.style
        }
    }
}
```

## Public Surface

### GalacticChrome

A second library in this package: window pieces with no terminal
in them. The library's own code depends on nothing, so an app can
take it without `Galactic`. An app that adds it still downloads
Galactic's other packages, without building them. To add it to a
target:

```swift
.product(name: "GalacticChrome", package: "Galactic")
```

Then `import GalacticChrome`. An app that uses a settings card
adds that import itself: `Galactic` doesn't re-export it.

- `SettingsCard` / `SettingsRow` — a titled group of settings, and
  a label with its control.
- `SettingsWindowController` — an app-modal Settings window that
  Escape closes and that takes its content's height.
- `SettingsTabItem` / `SettingsTabStrip` / `SettingsTabButton` —
  the row of icon tabs across its top.
- `SettingsNumberRow` / `NumberStep` — a number field with its unit
  and stepper, and what a step does to the text.
- `ThemePreference` / `AppearanceSettings` — the system, light or
  dark choice, saved in `UserDefaults` and applied to the whole
  app.
- `ThemeSwitcher` — that choice as three glyphs in a pill, the
  chosen one filled.
- `SavedWindow` / `WindowPlacement` — where a window was left,
  and where it opens on the screens connected now: scaled to its
  screen, then kept inside it. `WindowPlacement.restore` does that
  to an `NSWindow`. Keeping the value is the app's choice;
  `SavedWindow.load(from:)` and `save(to:)` keep it in
  `UserDefaults`.
- `SavedWindowWatcher` — hands the app a new `SavedWindow` as one
  window moves or resizes. Make it after the restore.
- `TitleBar` — a SwiftUI view at either end of a title bar, at a
  set width or its content's own; a tint for the bar alone; and an
  icon before the window's name. For the text beside the name, use
  SwiftUI's `navigationSubtitle(_:)`.
- `HistoryArrowButtons` / `HistoryArrow` — the back and forward
  chevrons of a title bar, each with its tooltip and whether it can
  be pressed.
- `SidebarToggleButton` — the button that shows and hides a sidebar
  on either side of a window.
- `SidebarResizeHandle` — the strip a drag resizes a sidebar by,
  within a range of widths, and its cursors. It draws nothing.
- `ClickThrough` — lets a click on a window behind another app
  reach what was clicked, web and text views too when the app names
  them.

### Engine

- `TerminalBackend` — protocol the host addresses. Encapsulates
  PTY lifecycle, IO, font/color/cursor configuration, scrollback
  capture, and viewport control.
- `TerminalBackendFactory` — constructs a backend for a given
  engine and pane kind.
- `TerminalEngine` — engine selector (`.swiftTerm` ships today;
  additional engines may be added in future releases).
- `TerminalPaneKind` — pane lifecycle classifier (`.session`,
  `.shell`).

### Pane composition

- `TerminalHostView` / `FocusableTerminalView` — the view a pane
  is mounted in. Owns file drops, focus routing, the find bar, and
  the scrollback overlay's lifecycle.
- `TerminalPane` / `BackendBackedPane` — what a host's pane type
  answers so shared code can drive it without knowing which pane
  it is. A host declines a behaviour by supplying the value that
  turns it off, never by leaving a member out.
- `TerminalPaneRegistry` / `TerminalPaneCoordinator` — pane lookup
  and per-tab lifecycle, so a tab's panes are registered in one
  place rather than once per host.
- `ShellLaunch` — argument and environment recipe for starting a
  login shell in a pane.
- `PaneSplitRatio` / `PaneSplitBounds`, `ShellPaneBar`,
  `TerminalFocus`, `TerminalTabCommands`, `TerminalIdentity` —
  split geometry, pane chrome, focus targets, tab-level key
  commands, and the terminal identity advertised to the child.
- `TerminalVisualBell`, `TerminalBellDebounce`,
  `VisualBellCadence`, `UnreadIndicator`, `TurnInterrupt` — bell
  handling, unread state, and interrupt bookkeeping.

### Agent submission

- `AgentHarness` — what a terminal-hosted agent must answer for a
  host to type at it: the bytes that commit a prompt, the pause
  between text and submit, the bounds on waiting for either, how a
  lost prompt is recovered, and which commands never report
  acceptance. Nothing about *which* agent.
- `ClaudeCodeHarness` / `BareREPLHarness` — the conformers. The
  second exists so one implementation cannot pass for a neutral
  default.
- `TerminalBackend.deliverPrompt(…)` — the whole automated send:
  compose, wait until the agent can read, write, pace, submit,
  watch for acceptance. One place, because it was three and each
  copy lost a different part of it.
- `SubmitVerification` / `SubmitRetryPolicy` — how a host reports
  that a prompt was taken, and whether an unconfirmed one gets the
  submit key pressed again. A retry never writes the text a second
  time. Both are values, so declining either is explicit.
- `ClaudeTranscriptReceipt` — a Claude Code acceptance signal read
  from the session transcript, which usually shows a prompt within a
  fraction of a second however late the agent's hooks run.
- `AgentInboxReceipts` — keeps the receipt of each inbox message a host
  typed and hasn't seen taken, so one whose record comes late can still
  be retired. Only a record with the message's text counts. Typing
  something whose record could pass for an earlier message's ends the
  look for that one, which keeps its mark. An inbox never types a
  message again by itself: it watches as long as three typings once
  took, then marks it.
- `ClaudeKeybindingsWriter` — reconciles a host's configured
  keystrokes with Claude Code's own keybindings file.

### Text entry

- `TextEntryBindings` — which keystrokes submit and which insert a
  newline, shared by the host's settings and the scrollback
  surface's composer. `displayLabels(for:)` spells a configured
  action's keystrokes for a reader, and returns nothing when
  nothing is bound — a composer hint drops the clause, a reference
  sheet draws a dash, and only the caller knows which it is.
- `Keystroke` — a key plus modifiers, with the codec for Claude
  Code's binding spellings and the reserved chord used for
  automated submission.
- `KeystrokeListEditor` — the settings control that binds them: a
  wrapping row of keystroke pills and a click-to-record capture
  field, with the rules governing what may be bound and what keeps
  a list from emptying.

### Scrollback surface

- `ScrollbackOverlayView` / `ScrollbackFactory` — the frozen
  buffer view a host presents over a live terminal, and its
  construction.
- `ScrollbackWebView` / `ScrollbackDropWebView` /
  `ScrollbackHTMLRenderer` — the web-backed surface, its file-drop
  variant, and the renderer that turns a snapshot into it.
- `AnnotationCoordinator` / `AnnotationMessage` / `ScrollbackNote`
  — annotations on scrollback content and the message protocol
  between the surface and its host.
- `SendToClaudeTarget` — where a surface's send routes, supplied
  by the host so the send inherits the readiness wait and pacing
  rather than reimplementing them.
- `SheetAlert` — host-presented confirmations for the surface.

### Find

- `FindBarView` / `FindBarPanelController` — the find chrome and
  its panel lifecycle.
- `WebViewFindController` — find over the scrollback surface.
- `ModalState` — whether a modal is up, so key handling defers.

### Search

- `FuzzyMatch` — subsequence or ordered-terms matching over short
  candidates, returning a relevance score and the character
  offsets that matched. Two readings of one query, because a rule
  that suits a label ruins a paragraph: a gap-anywhere
  subsequence finds "Move to Icebox" from "mti" and finds almost
  everything in a page of prose. The offsets are what a caller
  highlights from, so the highlight cannot disagree with the
  filter about what matched.

### Cheat sheet

A ⌘/ reference the host mounts over its own window: a search
field, rows grouped under headings, and dimming for the rows that
are not usable right now. The host resolves what its keystrokes
are and whether each is live; nothing here knows what a binding or
a surface is.

- `CheatSheetRow` / `CheatSheetSection` — the seam. Pre-resolved
  values: the keystroke text, the condition in words, and whether
  that condition holds. Row ids are the host's to supply and must
  be unique across the whole sheet, since one container holds
  every row.
- `CheatSheetPresenter` — whether the sheet is up, and the
  sections it opened with. Asks the host for them once, as it
  opens, so availability is a snapshot rather than a live read —
  the sheet's own search field takes focus as it appears, and a
  host reading focus afterwards would dim every row. Also carries
  the stand-down gate a host's other key monitors read.
- `CheatSheetView` — the sheet itself, mounted by the host in its
  own view tree. An overlay rather than a panel: a second
  key-window-stealing panel buys nothing here and costs the
  key/main-window questions the existing panels already cost.
- `CheatSheetSearch` — what a query keeps and where it landed, per
  rendered field. The section title and a row's aliases are
  searched but never highlighted, because neither is drawn on the
  row.
- `CheatSheetGlyphs` — modifier glyphs spelled out in words, so a
  query can reach a chord none of whose characters a keyboard can
  type into a field.

### Scrollback capture

- `ScrollbackSnapshot` — frozen buffer state at capture time,
  iterated by chrome to produce any output format.
- `ScrollbackCell` / `ScrollbackCellStyle` — engine-agnostic
  per-cell representation, with character, column width, and
  style triple.
- `ScrollbackColor` — cell color (theme default, default-
  inverted, indexed ANSI 256, or direct 24-bit truecolor).
- `ScrollbackAttributes` — SGR attribute option set (bold,
  italic, underline, inverse, dim, invisible, crossed-out,
  blink).

### Finding files

The file picker and Search in Files read a folder when someone
searches it, and keep nothing between searches. A read goes from
the top of the folder down for up to two seconds, so a repository
is read whole and a very wide folder is read near its top. Typing
a folder's name reads on inside it, and "Search deeper" reads the
rest until it ends or is stopped.

- `SkippedFolders`: the folder names a search never goes into, a
  built-in list plus what someone chose, kept in one file every
  host shares.
- `SkippedFoldersSettingsView`: the settings card that edits it.

### Reading files

Given a file, render it and let a reader mark it up. A host
supplies content and a place to keep annotations; everything about
building the page, anchoring into it, and preserving a composer
across a rebuild happens here.

- `FileKind` — what a file is, resolved from its name and (for
  the one extension where the name is not enough) its first line.
  Answers which renderer opens it, how that renderer anchors, its
  highlight language, and a default size ceiling. A kind this
  package has no renderer for resolves to `.unhandled` carrying
  the extension, which is how a host adds a reader of its own
  without this table learning about it.
- `ReaderHostView` — hosts a reader's page. Takes what the page is
  built from as a `reloadToken`, how to build it, and how to build
  the script that annotates it. Rebuilds when the token changes,
  rescuing anything half-written in a composer on the way.
- `ReaderDocument` — assembles the page: shell, theme, the
  reader's own rules, and the card scripts in the order they have
  to load. `annotationStyleTag` and `cardScriptTags` are callable
  on their own, for a document that arrived with its own markup
  and gets the annotation layer spliced in rather than built
  around it.
- `ReaderTheme` — the eight colour roles a reader document is
  drawn in. `ReaderFont` — its two font stacks.
- `ReaderWebView` — the web view a reader is hosted in, with the
  AppKit accommodations a document needs: key-view isolation,
  function-key silence, zoom, and file drops.
- `ReaderAssets` — the vendored highlighting and diagram bundles,
  inlined into a page. The diagram bundle is large; ask a
  `FileKind` whether the page needs it.
- `HTMLEscape` — escaping for text spliced into a page, and the
  same escape as JavaScript for a page that renders rows of its
  own after load.

Renderers, each declaring the anchoring for the markup it emits:
`SourceRenderer`, `MarkdownRenderer`, `HTMLRenderer`,
`TableRenderer`, `TranscriptRenderer`, `ImageRenderer`,
`MermaidRenderer`.

### Annotating a document

- `ReaderAnnotation` — what a reader needs to see of an
  annotation. A protocol rather than a type, because an annotation
  is something a host already stores; everything anchor-shaped
  defaults to nil, so a store that only produces line ranges
  declares three members.
- `ReaderAnchorType` — line, row, block, diff, or whole-document.
  Complete rather than matched to what any one renderer emits.
- `ReaderAnchoring` — how a renderer's markup is anchored, and
  which anchor kinds that renderer will place. One value, because
  the two disagreeing is how a rebuild comes to show a different
  set of cards than the initial load.
- `buildAnnotationInitJS` — hands a reader's annotation state to
  the page, screening on the way through.

### Markdown

- `MarkdownDocument` — the one place markdown is parsed.
- `MarkdownAttributedText` — markdown as styled text, for a
  surface that is not a web view.

Two emitters over one parse. The formats genuinely differ — a
tooltip cannot host a web view — but the parse must not, because
two parsers disagree quietly about nested lists and task items and
the same document then reads differently depending on which
surface shows it.

### Links

- `OpenableAddress` — whether an address may be opened: `http` and
  `https` with a host, and `mailto` with an address. Takes the
  address as text and returns the URL to open, or nil. It is also
  what decides which links `MarkdownAttributedText` makes live; any
  other is drawn as text, with its address.

### Configuration

- `GalacticConfiguration` — protocol the host's settings type
  conforms to. Defines the minimal terminal-domain configuration
  the engine bridge reads at apply time.
- `TerminalColorTheme` — color theme value type with hex-coded
  foreground, background, and 16-entry ANSI palette. Ships with
  thirteen built-in themes.
- `TerminalPaletteColor` — backend-agnostic 16-bit RGB palette
  entry.
- `ShellCursorStyle` — cursor shape selector (block, underline,
  vertical bar) paired at apply time with a blink flag to pick
  the engine's concrete cursor style.

### Utility

- `TerminalDisplayThrottle` — singleton pause primitive for
  suppressing redraw during host-side animations.
- `resolveTerminalFont(family:size:)` — font-family-to-`NSFont`
  resolution with a monospaced fallback for unknown families.
- `ProcessRunner` / `ProcessRunError` — runs a subprocess and
  drains its output without parking a thread for the process's
  lifetime.
- `GalacticLog` — where shared code logs. Discards by default; a
  host installs a sink to route the submission trail into its own
  log, which is the one record distinguishing bytes sent wrongly
  from bytes sent too early.
- `TerminalTimelineRecorder` / `TerminalTimelineEvent` — pane
  lifecycle events a host can record.
- `JavaScriptLiteral` — escaping for values interpolated into the
  scrollback surface's scripts.
- `ApplicationLifecycle`, `TerminalHostBackground`,
  `TerminalFontSizeBounds`, `ScrollToEnterScrollback`,
  `TextInputWarmup` — lifecycle hooks, host background colour,
  zoom bounds, the scroll-to-enter gesture, and first-keystroke
  warmup.

## Dependencies

Galactic depends on
[`kellyredding/SwiftTerm`](https://github.com/kellyredding/SwiftTerm),
a fork of
[`migueldeicaza/SwiftTerm`](https://github.com/migueldeicaza/SwiftTerm)
with patches required for the engine bridge. SwiftTerm is
MIT-licensed.

It also depends on
[`swiftlang/swift-markdown`](https://github.com/swiftlang/swift-markdown)
for the markdown subsystem, which every consumer inherits. That
is the point rather than a cost: a host that renders markdown
anywhere should render it from this parse, not stand up a second
one. Apache-2.0 with a Runtime Library Exception.

The vendored highlighting and diagram bundles ship as package
resources — [highlight.js](https://highlightjs.org) (BSD-3-Clause)
and [Mermaid](https://mermaid.js.org) (MIT), each inlined into a
reader's page rather than fetched.

## License

MIT. See [LICENSE](LICENSE).
