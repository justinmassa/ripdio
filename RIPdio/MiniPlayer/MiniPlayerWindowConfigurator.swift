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
        // The flip lets the content's height range grow, which can make SwiftUI mark the window
        // resizable again: the strip's height is only ever changed by the flip.
        nsView.window?.styleMask.remove(.resizable)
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
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window, let model else { return }
            guard model.attachMiniWindow(window) else { return }
            AppearanceController.shared.start()
            window.title = "RIPdio"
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

        /// Puts the strip back where it was (top-left corner only: the size is the strip's own),
        /// then keeps saving its frame under the same name.
        private func restorePosition(of window: NSWindow) {
            let size = window.frame.size
            if window.setFrameUsingName(MiniPlayerMetric.frameAutosaveName) {
                let saved = window.frame
                window.setFrame(NSRect(x: saved.minX, y: saved.maxY - size.height, width: size.width, height: size.height),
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
