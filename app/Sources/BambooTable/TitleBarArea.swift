import AppKit
import SwiftUI

/// The empty part of the title bar: it moves the window, and a double-click makes it as large as the screen or puts it back.
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleBarView { TitleBarView() }
    func updateNSView(_ view: TitleBarView, context: Context) {}
}

final class TitleBarView: NSView {
    private var monitor: Any?

    // Else the window takes the clicks before this view sees them.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The window's own title bar still takes most of this height: there it moves the window, and here it is
    // asked for double-clicks first.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.takes(event) == true ? nil : event
        }
    }

    /// A button over this view is hit in its place.
    func takes(_ event: NSEvent) -> Bool {
        guard event.clickCount == 2, let window, event.window === window, window.attachedSheet == nil,
              window.contentView?.superview?.hitTest(event.locationInWindow) === self else { return false }
        window.toggleFullSize()
        return true
    }

    // From the drag and not from the first click, which would swallow the second.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { window?.performDrag(with: event) }
}

extension NSWindow {
    static let sizeBeforeKey = "frameBeforeFullSize"

    /// Fills the screen, or goes back to the frame from before that.
    func toggleFullSize(animated: Bool = true) {
        guard !styleMask.contains(.fullScreen), let screen = screen ?? .main else { return }
        let whole = screen.visibleFrame
        let defaults = UserDefaults.standard
        let isWhole = abs(frame.minX - whole.minX) < 2 && abs(frame.minY - whole.minY) < 2
            && abs(frame.width - whole.width) < 2 && abs(frame.height - whole.height) < 2
        guard isWhole else {
            // Kept, as the window opens at the size it was closed with.
            defaults.set(NSStringFromRect(frame), forKey: Self.sizeBeforeKey)
            return setFrame(whole, display: true, animate: animated)
        }
        var before = defaults.string(forKey: Self.sizeBeforeKey).map(NSRectFromString) ?? .zero
        // Never kept, or on a screen that is gone.
        if before.width < 100 || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(before) }) {
            before = whole.insetBy(dx: whole.width * 0.12, dy: whole.height * 0.1)
        }
        setFrame(before, display: true, animate: animated)
    }
}
