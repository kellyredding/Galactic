import AppKit

/// Hands over where one window is each time that changes: on a move, a change of
/// screen, the end of a live resize, and any other resize at once. It is not the
/// window's delegate, and watches for as long as it is kept.
///
/// Make it after `WindowPlacement.restore`, so that placing the window saves
/// nothing over what was saved.
@MainActor
public final class SavedWindowWatcher: NSObject {
    private weak var window: NSWindow?
    private let save: (SavedWindow) -> Void

    /// Starts watching `window`; `save` gets each new place.
    public init(window: NSWindow, save: @escaping (SavedWindow) -> Void) {
        self.window = window
        self.save = save
        super.init()
        // Selector observers end with the object, so there is no removal.
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didEndLiveResizeNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: window)
    }

    @objc private func changed() {
        guard let window, let saved = SavedWindow(window) else { return }
        save(saved)
    }

    /// A drag saves once, at its end.
    @objc private func resized() {
        if window?.inLiveResize == false { changed() }
    }
}
