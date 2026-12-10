import AppKit
import ObjectiveC
import SwiftUI

/// Gap between the panel and the screen's right edge.
let panelMargin: CGFloat = 6

/// The frame a panel of `size` must have to sit in the top-right corner of a screen's usable
/// area (`visible`: below the menu bar, beside the Dock; screen coordinates, y pointing up).
func pinnedFrame(size: NSSize, visible: NSRect) -> NSRect {
    NSRect(x: visible.maxX - panelMargin - size.width, y: visible.maxY - size.height,
           width: size.width, height: size.height)
}

/// Keeps the menu bar panel in the top-right corner of its screen, attached to the menu bar.
///
/// AppKit places the panel under the status icon and, when a page is taller or shorter,
/// animates it to the new size around a fixed bottom edge, so the top moves. Moving it back
/// afterwards is visible as a jump. Instead every frame the panel is about to get is replaced
/// by the pinned one before it is applied: the top edge never moves.
enum FramePin {
    private static var pinnedKey = 0
    private static var patched = Set<String>()

    static func install(on window: NSWindow) {
        if ProcessInfo.processInfo.environment["AIWATCHER_NOPIN"] != nil { return }
        objc_setAssociatedObject(window, &pinnedKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // The window's own class, not the subclass key-value observing may have put in front.
        guard var cls: AnyClass = object_getClass(window) else { return }
        while NSStringFromClass(cls).hasPrefix("NSKVONotifying_"), let parent = class_getSuperclass(cls) { cls = parent }
        DebugHook.log("pin install on \(NSStringFromClass(cls)) (isa \(NSStringFromClass(object_getClass(window)!))) frame \(window.frame)")
        if patched.insert(NSStringFromClass(cls)).inserted { patch(cls) }
        DispatchQueue.main.async { apply(to: window) }
    }

    /// Puts the window where it belongs now, if it is not there.
    static func apply(to window: NSWindow) {
        guard isPinned(window) else { return }
        let target = frame(for: window.frame, window: window)
        if !close(window.frame, target) { window.setFrame(target, display: true) }
    }

    private static func isPinned(_ window: NSWindow) -> Bool {
        objc_getAssociatedObject(window, &pinnedKey) as? Bool == true
    }

    private static func close(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// The pinned frame for a proposed one, on the screen the proposal is on.
    private static func frame(for proposed: NSRect, window: NSWindow) -> NSRect {
        let centre = NSPoint(x: proposed.midX, y: proposed.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(centre) } ?? window.screen ?? NSScreen.main
        guard let screen else { return proposed }
        return pinnedFrame(size: proposed.size, visible: screen.visibleFrame)
    }

    /// Every frame or position the panel is asked to take is rewritten to the pinned one before
    /// it is applied, and applied with NSWindow's own implementation: SwiftUI's panel class
    /// overrides the setters to snap the panel back under its status icon.
    /// Nothing is corrected afterwards from inside a move or resize notification: a frame set
    /// there is undone.
    private static func patch(_ cls: AnyClass) {
        typealias SetFrame = @convention(c) (NSWindow, Selector, NSRect, Bool) -> Void
        typealias SetFrameAnimated = @convention(c) (NSWindow, Selector, NSRect, Bool, Bool) -> Void
        typealias SetPoint = @convention(c) (NSWindow, Selector, NSPoint) -> Void

        func plain<T>(_ selector: Selector, as type: T.Type) -> T? {
            class_getInstanceMethod(NSWindow.self, selector).map { unsafeBitCast(method_getImplementation($0), to: type) }
        }

        let setFrame = #selector(NSWindow.setFrame(_:display:))
        if let method = class_getInstanceMethod(cls, setFrame), let base = plain(setFrame, as: SetFrame.self) {
            let original = unsafeBitCast(method_getImplementation(method), to: SetFrame.self)
            let block: @convention(block) (NSWindow, NSRect, Bool) -> Void = { window, rect, display in
                guard isPinned(window) else { return original(window, setFrame, rect, display) }
                let target = frame(for: rect, window: window)
                if DebugHook.enabled { DebugHook.log("setFrame:display: \(rect) -> \(target)") }
                base(window, setFrame, target, display)
            }
            replace(cls, setFrame, method, imp_implementationWithBlock(block))
        }

        let animated = #selector(NSWindow.setFrame(_:display:animate:))
        if let method = class_getInstanceMethod(cls, animated), let base = plain(animated, as: SetFrameAnimated.self) {
            let original = unsafeBitCast(method_getImplementation(method), to: SetFrameAnimated.self)
            let block: @convention(block) (NSWindow, NSRect, Bool, Bool) -> Void = { window, rect, display, animate in
                if DebugHook.enabled { DebugHook.log("setFrame:display:animate: \(rect) animate=\(animate)") }
                if isPinned(window) {
                    // No animation: it would grow the panel from the wrong edge.
                    base(window, animated, frame(for: rect, window: window), display, false)
                } else {
                    original(window, animated, rect, display, animate)
                }
            }
            replace(cls, animated, method, imp_implementationWithBlock(block))
        }

        let setOrigin = #selector(NSWindow.setFrameOrigin(_:))
        if let method = class_getInstanceMethod(cls, setOrigin), let base = plain(setOrigin, as: SetPoint.self) {
            let original = unsafeBitCast(method_getImplementation(method), to: SetPoint.self)
            let block: @convention(block) (NSWindow, NSPoint) -> Void = { window, point in
                guard isPinned(window) else { return original(window, setOrigin, point) }
                let target = frame(for: NSRect(origin: point, size: window.frame.size), window: window).origin
                if DebugHook.enabled { DebugHook.log("setFrameOrigin: \(point) -> \(target)") }
                base(window, setOrigin, target)
            }
            replace(cls, setOrigin, method, imp_implementationWithBlock(block))
        }

        let setTopLeft = #selector(NSWindow.setFrameTopLeftPoint(_:))
        if let method = class_getInstanceMethod(cls, setTopLeft), let base = plain(setTopLeft, as: SetPoint.self) {
            let original = unsafeBitCast(method_getImplementation(method), to: SetPoint.self)
            let block: @convention(block) (NSWindow, NSPoint) -> Void = { window, point in
                guard isPinned(window) else { return original(window, setTopLeft, point) }
                let size = window.frame.size
                let pinned = frame(for: NSRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height),
                                   window: window)
                if DebugHook.enabled { DebugHook.log("setFrameTopLeftPoint: \(point) -> \(pinned.origin)") }
                base(window, setTopLeft, NSPoint(x: pinned.minX, y: pinned.maxY))
            }
            replace(cls, setTopLeft, method, imp_implementationWithBlock(block))
        }
    }

    /// Overrides an inherited method on `cls`, or swaps the implementation it already has.
    private static func replace(_ cls: AnyClass, _ selector: Selector, _ method: Method, _ imp: IMP) {
        if !class_addMethod(cls, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }
}

/// Put behind the panel's content to pin the window it ends up in.
struct TopPinner: NSViewRepresentable {
    func makeNSView(context: Context) -> PinView { PinView() }
    func updateNSView(_ view: PinView, context: Context) {}

    final class PinView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            FramePin.install(on: window)
            // A safety net for a path past the patched methods. It runs after the notification
            // has returned, never inside it.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    if DebugHook.enabled, let window {
                        DebugHook.log("\(name.rawValue) frame \(window.frame)")
                    }
                    DispatchQueue.main.async { if let window { FramePin.apply(to: window) } }
                })
            }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
