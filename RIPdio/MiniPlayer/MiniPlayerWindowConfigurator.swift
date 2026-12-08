import AppKit
import SwiftUI

/// What AppKit has to do for the strip: float (or not), show on every Space, a fixed size, the
/// remembered position, and appearing without taking keyboard focus on the launch restore. The
/// standard title-bar buttons are hidden: a 64pt strip can't centre them (their title bar is
/// 28pt), so the strip draws its own small close and minimize buttons (`MiniWindowButtons`).
struct MiniPlayerWindowConfigurator: NSViewRepresentable {
    let model: AppModel
    /// The window's content height: always exactly the SwiftUI content's (the strip, or the flip
    /// side). Set on attach without animation and kept in step whenever it changes.
    var contentHeight: CGFloat = MiniPlayerMetric.height
    /// Animate height changes (false with Reduce Motion).
    var animated = true
    /// Called once the window has reached a new `contentHeight`.
    var onResized: @MainActor (CGFloat) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.model = model
        view.contentHeight = contentHeight
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Applied live when the Settings switch changes.
        nsView.window?.level = model.miniPlayerFloats ? .floating : .normal
        // SwiftUI can mark the window resizable again: its height is only ever set from here.
        nsView.window?.styleMask.remove(.resizable)
        guard let view = nsView as? ConfiguringView else { return }
        view.contentHeight = contentHeight
        view.onResized = onResized
        view.applyHeight(animated: animated)
    }

    /// Grows or shrinks the strip's content to `height`, keeping its top edge where it is (the
    /// window grows downward). Task 3's flip uses this.
    @MainActor
    static func setContentHeight(_ height: CGFloat, of window: NSWindow, animated: Bool) {
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - height) > 0.5 else { return }
        var frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - height,
                                                            width: content.width, height: height))
        frame.origin.y = window.frame.maxY - frame.height
        window.setFrame(frame, display: true, animate: animated)
    }

    /// The flip's resize: animates the content to `height` with the top edge fixed (the window
    /// grows or shrinks at the bottom). Instant when `animated` is false (Reduce Motion).
    @MainActor
    static func animateHeight(to height: CGFloat, of window: NSWindow, animated: Bool,
                              completion: (@MainActor () -> Void)? = nil) {
        window.styleMask.remove(.resizable)
        let content = window.contentRect(forFrameRect: window.frame)
        guard animated, abs(content.height - height) > 0.5 else {
            setContentHeight(height, of: window, animated: false)
            completion?()
            return
        }
        var frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - height,
                                                            width: content.width, height: height))
        frame.origin.y = window.frame.maxY - frame.height
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated { completion?() }
        })
    }

    final class ConfiguringView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        weak var model: AppModel?
        var contentHeight = MiniPlayerMetric.height
        var onResized: @MainActor (CGFloat) -> Void = { _ in }
        /// The height last given to the window; nil until it has been attached.
        private var appliedHeight: CGFloat?
        private var observers: [NSObjectProtocol] = []

        /// Brings the window's content to `contentHeight` (top edge fixed), once per change.
        func applyHeight(animated: Bool) {
            guard let window, let applied = appliedHeight, applied != contentHeight else { return }
            let height = contentHeight
            appliedHeight = height
            MiniPlayerWindowConfigurator.animateHeight(to: height, of: window,
                                                       animated: animated && window.isVisible) { [weak self] in
                // Never inside SwiftUI's update (an instant resize finishes synchronously).
                DispatchQueue.main.async { self?.onResized(height) }
            }
        }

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
            restorePosition(of: window)
            // Exactly the content's height, whatever size SwiftUI or the saved frame gave it.
            MiniPlayerWindowConfigurator.setContentHeight(contentHeight, of: window, animated: false)
            appliedHeight = contentHeight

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

        /// Puts the strip back where it was (its top-left corner only, never the saved height: the
        /// height is the content's), then keeps saving its frame under the same name.
        private func restorePosition(of window: NSWindow) {
            let frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: MiniPlayerMetric.width,
                                                                height: contentHeight))
            if window.setFrameUsingName(MiniPlayerMetric.frameAutosaveName) {
                let saved = window.frame
                window.setFrame(NSRect(x: saved.minX, y: saved.maxY - frame.height, width: frame.width, height: frame.height),
                                display: false)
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
