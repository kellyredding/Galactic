import AppKit
import SwiftUI

/// A Settings window shown app-modal: it takes every key while open, Escape
/// closes it unless a sheet is over it, and it sizes itself to its content's
/// natural height.
@MainActor
public final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var escapeMonitor: Any?
    /// True from a call to `show()` until the modal loop it leads to has returned.
    private var isShowing = false
    private let onOpen: () -> Void
    private let onClose: () -> Void

    /// Activates the app and runs the window's modal loop, returning once the
    /// loop has ended; a test stands in for it.
    var runModal: (NSWindow) -> Void = { window in
        NSApp.activate(ignoringOtherApps: true)
        NSApp.runModal(for: window)
    }

    /// `onOpen` runs each time the window is about to appear, `onClose` as it is dismissed.
    public init(title: String, content: AnyView, onOpen: @escaping () -> Void = {},
                onClose: @escaping () -> Void = {}) {
        self.onOpen = onOpen
        self.onClose = onClose
        let hosting = NSHostingController(rootView: content)
        // Without it a shorter tab can leave the window at the tallest one's height.
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = title
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    /// Not built from a nib.
    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the window and runs it modally, or brings it forward when it is up.
    /// Asked again before it opens or while its modal loop runs, it opens no
    /// second time: a window that is visible comes forward, and that is all.
    public func show() {
        if isShowing {
            if let window, window.isVisible { window.makeKeyAndOrderFront(nil) }
            return
        }
        isShowing = true
        // Started on the run loop's next pass: from a click handler the modal takes
        // no clicks, and from a main-queue block every async update stalls until it closes.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.present() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func present() {
        defer { isShowing = false }
        guard let window else { return }
        if window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        onOpen()
        window.center()
        window.makeKeyAndOrderFront(nil)

        // The hosting view takes Escape before the responder chain sees it.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.window?.attachedSheet == nil else { return event }
            self.dismiss()
            return nil
        }

        runModal(window)

        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    private func dismiss() {
        onClose()
        NSApp.stopModal()
        // orderOut, not close: close animates on a display-link thread that can
        // crash if the controller goes mid-animation.
        window?.orderOut(nil)
    }

    /// The close button dismisses, as Escape does.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }
}
