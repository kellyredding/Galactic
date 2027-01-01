import Foundation

/// A connected screen, as a restore sees it.
struct ScreenInfo: Equatable, Sendable {
    /// The screen's name.
    let name: String
    /// The whole screen.
    let frame: CGRect
    /// What of it a window may cover.
    let visibleFrame: CGRect

    /// A screen.
    init(name: String, frame: CGRect, visibleFrame: CGRect) {
        self.name = name
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// The rule for where a saved window opens.
public enum WindowPlacement {
    /// Where `saved` opens on `screens`, the main screen first; nil with no
    /// screens, or a saved screen with no size.
    ///
    /// Its screen is the one with its name and place, else the first with its
    /// name, since two displays of one model share a name; with that screen gone
    /// it is the main screen. The window keeps its place and size relative to the
    /// screen, so one that moved or changed size carries it along, and it ends at
    /// least `minSize` and inside the screen's visible area, which wins when it
    /// is the smaller.
    static func frame(for saved: SavedWindow, on screens: [ScreenInfo], minSize: CGSize) -> CGRect? {
        // `size`, not `width`, which reads a negative size as a positive one.
        let from = saved.screenFrame
        guard let main = screens.first, from.size.width > 0, from.size.height > 0 else { return nil }
        let target = screens.first { $0.name == saved.screenName && $0.frame == from }
            ?? screens.first { $0.name == saved.screenName }
            ?? main
        let to = target.frame
        let scaleX = to.width / from.width
        let scaleY = to.height / from.height
        let area = target.visibleFrame
        let width = min(max(saved.frame.size.width * scaleX, minSize.width), area.width)
        let height = min(max(saved.frame.size.height * scaleY, minSize.height), area.height)
        let x = to.origin.x + (saved.frame.origin.x - from.origin.x) * scaleX
        let y = to.origin.y + (saved.frame.origin.y - from.origin.y) * scaleY
        return CGRect(
            x: min(max(x, area.minX), area.maxX - width),
            y: min(max(y, area.minY), area.maxY - height),
            width: width,
            height: height
        )
    }
}
