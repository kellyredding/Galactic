import AppKit

extension ScreenInfo {
    /// `screen` as a restore sees it.
    @MainActor
    init(_ screen: NSScreen) {
        self.init(name: screen.localizedName, frame: screen.frame, visibleFrame: screen.visibleFrame)
    }
}

extension SavedWindow {
    /// Where `window` is now; nil with no screen, or in full screen, so that it
    /// reopens at the frame it will return to.
    @MainActor
    public init?(_ window: NSWindow) {
        guard let screen = window.screen, !window.styleMask.contains(.fullScreen) else { return nil }
        self.init(frame: window.frame, screenName: screen.localizedName, screenFrame: screen.frame)
    }
}

extension WindowPlacement {
    /// Puts `window` where `saved` says on the screens connected now, and leaves
    /// it alone with nothing saved or no place for it. `minSize` is a frame size,
    /// as `NSWindow.minSize` is.
    @MainActor
    public static func restore(_ window: NSWindow, to saved: SavedWindow?, minSize: CGSize) {
        guard let saved,
              let frame = frame(for: saved, on: NSScreen.screens.map { ScreenInfo($0) }, minSize: minSize)
        else { return }
        window.setFrame(frame, display: false)
    }
}
