import Foundation

/// A window's frame and the screen it was on, kept between launches. Where it is
/// kept is the app's choice.
public struct SavedWindow: Equatable, Sendable {
    /// The window's frame, in screen coordinates.
    public var frame: CGRect
    /// Its screen's name.
    public var screenName: String
    /// Its screen's frame, in screen coordinates.
    public var screenFrame: CGRect

    /// A window's place, as the app kept it.
    public init(frame: CGRect, screenName: String, screenFrame: CGRect) {
        self.frame = frame
        self.screenName = screenName
        self.screenFrame = screenFrame
    }
}

// MARK: - In UserDefaults

extension SavedWindow {
    private enum Key {
        static let frame = "windowFrame"
        static let screenName = "windowScreenName"
        static let screenFrame = "windowScreenFrame"
    }

    /// Nil unless all three read: a frame without its screen cannot be placed.
    public static func load(from defaults: UserDefaults) -> SavedWindow? {
        guard let frame = defaults.string(forKey: Key.frame).flatMap(CGRect.init(defaultsText:)),
              let screenName = defaults.string(forKey: Key.screenName),
              let screenFrame = defaults.string(forKey: Key.screenFrame)
                  .flatMap(CGRect.init(defaultsText:))
        else { return nil }
        return SavedWindow(frame: frame, screenName: screenName, screenFrame: screenFrame)
    }

    /// Saves it under `windowFrame`, `windowScreenName` and `windowScreenFrame`,
    /// each frame as "x y width height".
    public func save(to defaults: UserDefaults) {
        defaults.set(frame.defaultsText, forKey: Key.frame)
        defaults.set(screenName, forKey: Key.screenName)
        defaults.set(screenFrame.defaultsText, forKey: Key.screenFrame)
    }
}

extension CGRect {
    var defaultsText: String {
        "\(Double(origin.x)) \(Double(origin.y)) \(Double(size.width)) \(Double(size.height))"
    }

    init?(defaultsText: String) {
        let parts = defaultsText.split(separator: " ").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        self.init(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
}
