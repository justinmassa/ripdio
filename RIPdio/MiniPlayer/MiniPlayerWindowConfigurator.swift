import AppKit
import SwiftUI

/// What AppKit has to do for the strip: float (or not), show on every Space, a fixed size, the
/// remembered position, and appearing without taking keyboard focus on the launch restore. The
/// standard title-bar buttons are hidden: a 64pt strip can't centre them (their title bar is
/// 28pt), so the strip draws its own small close and minimize buttons (`MiniWindowButtons`).
struct MiniPlayerWindowConfigurator: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Applied live when the Settings switch changes.
        nsView.window?.level = model.miniPlayerFloats ? .floating : .normal
        // SwiftUI can mark the window resizable again: its height is only ever set by `setHeight`.
        nsView.window?.styleMask.remove(.resizable)
    }

    /// The frame for `height` with the top edge where it is now. It is the window FRAME's height:
    /// the title bar is hidden and the content fills the frame (`fullSizeContentView`), so no
    /// title bar is added (converting through the content rect added a 32pt band).
    @MainActor
    static func frame(height: CGFloat, of window: NSWindow) -> NSRect {
        let current = window.frame
        return NSRect(x: current.minX, y: current.maxY - height, width: MiniPlayerMetric.width, height: height)
    }

    /// The only place the strip's height changes: the window frame to `height`
    /// (`MiniPlayerLayout.windowHeight`), top edge fixed, so it grows and shrinks at the bottom.
    /// Animated over 0.25 s, or at once (Reduce Motion, hidden window). `completion` always runs on
    /// a later main-queue turn, never inside a SwiftUI update.
    @MainActor
    static func setHeight(_ height: CGFloat, of window: NSWindow, animated: Bool,
                          completion: (@MainActor () -> Void)? = nil) {
        window.styleMask.remove(.resizable)
        let target = frame(height: height, of: window)
        let finish = { DispatchQueue.main.async { completion?() } }
        guard animated, window.isVisible, abs(window.frame.height - height) > 0.5 else {
            if window.frame != target { window.setFrame(target, display: true) }
            finish()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(target, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated { completion?() }
        })
    }

    final class ConfiguringView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        weak var model: AppModel?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window, let model else { return }
            guard model.attachMiniWindow(window) else { return }
            AppearanceController.shared.start()
            window.title = "RIPdio"
            // Nothing white can show, even for a moment, wherever the content doesn't reach.
            window.backgroundColor = .black
            window.isOpaque = true
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.styleMask.remove(.resizable)
            // Not movable by background: that drags the window from the scrubber too. The strip
            // moves by its empty areas instead (`MiniDragArea`).
            window.isMovableByWindowBackground = false
            window.collectionBehavior.insert(.canJoinAllSpaces)
            window.level = model.miniPlayerFloats ? .floating : .normal
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = true
            }
            // Exactly the strip's height (a new strip is never flipped), whatever size SwiftUI or
            // the saved frame gave it; only the saved top-left corner is used.
            restorePosition(of: window)

            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                    object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    self?.model?.miniWindowWillClose(window)
                }
            })

            let quiet = model.consumeMiniOpensQuietly()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                // The launch restore: in front of the other windows, but not key, so whatever the
                // person is typing in keeps the keyboard.
                if quiet { window.orderFrontRegardless() }
            }
        }

        /// Puts the strip back where it was (its top-left corner only, never the saved height),
        /// at exactly the strip's height, then keeps saving its frame under the same name.
        private func restorePosition(of window: NSWindow) {
            let height = MiniPlayerMetric.height
            if window.setFrameUsingName(MiniPlayerMetric.frameAutosaveName) {
                let saved = window.frame
                window.setFrame(NSRect(x: saved.minX, y: saved.maxY - height, width: MiniPlayerMetric.width, height: height),
                                display: false)
            } else {
                window.setFrame(MiniPlayerWindowConfigurator.frame(height: height, of: window), display: false)
            }
            window.setFrameAutosaveName(MiniPlayerMetric.frameAutosaveName)
        }
    }
}

/// Behind the strip's controls: dragging an empty part of the strip moves the window. Buttons and
/// the scrubber sit above it, so they keep their clicks and drags.
struct MiniDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
