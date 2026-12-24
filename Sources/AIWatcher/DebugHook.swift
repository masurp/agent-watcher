import AppKit

/// Remote control for debugging window behaviour, which cannot be seen from a terminal.
/// Only active when AIWATCHER_DEBUG_LOG names a file to log to. Commands arrive as the object
/// of the distributed notification "nl.masur.aiwatcher.debug":
///   panel            click the menu bar icon (opens or closes the panel)
///   page:<name>      show "sessions", "local" or an ssh host's page in the panel
///   dashboard        open the dashboard window
///   frames           log every window's class, frame and visibility
enum DebugHook {
    static let path = ProcessInfo.processInfo.environment["AIWATCHER_DEBUG_LOG"]
    static var enabled: Bool { path != nil }

    static func log(_ text: String) {
        guard let path else { return }
        let line = String(format: "%.3f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + text + "\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
        }
    }

    static func start(store: Store) {
        guard enabled else { return }
        log("debug hook started")
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("nl.masur.aiwatcher.debug"), object: nil, queue: .main) { note in
            let command = note.object as? String ?? ""
            log("command: \(command)")
            if command == "activate" {
                NSApp.activate(ignoringOtherApps: true)
            } else if command == "panel" {
                func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
                let button = NSApp.windows.compactMap { $0.contentView }.flatMap(all)
                    .compactMap { $0 as? NSStatusBarButton }.first
                log(button == nil ? "no status bar button found" : "clicking status bar button")
                button?.performClick(nil)
            } else if command.hasPrefix("page:") {
                let name = String(command.dropFirst(5))
                store.page = name == "sessions" ? .sessions : .machine(name == "local" ? "" : name)
            } else if command.hasPrefix("force:") {
                // force:x,y  move the panel with NSWindow's own setFrame, past any override
                let parts = command.dropFirst(6).split(separator: ",").compactMap { Double($0) }
                if parts.count == 2, let w = NSApp.windows.first(where: { $0.className.contains("MenuBarExtraWindow") }) {
                    typealias SetFrame = @convention(c) (NSWindow, Selector, NSRect, Bool) -> Void
                    let sel = #selector(NSWindow.setFrame(_:display:))
                    let base = unsafeBitCast(method_getImplementation(class_getInstanceMethod(NSWindow.self, sel)!), to: SetFrame.self)
                    var r = w.frame; r.origin = NSPoint(x: parts[0], y: parts[1])
                    base(w, sel, r, true)
                    log("right after NSWindow's own setFrame to \(r.origin): \(w.frame)")
                }
            } else if command == "dashboard" {
                DashboardWindowController.shared.show(store: store)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { frames() }
        }
    }

    static func frames() {
        let top = NSScreen.main.map { "screen usable: right \(Int($0.visibleFrame.maxX)) top \(Int($0.visibleFrame.maxY))" } ?? ""
        log(top)
        for w in NSApp.windows {
            let f = w.frame
            log("  \(w.className) visible=\(w.isVisible) opaque=\(w.isOpaque) x=\(Int(f.minX)) right=\(Int(f.maxX)) top=\(Int(f.maxY)) w=\(Int(f.width)) h=\(Int(f.height)) fits=\(Int(w.contentView?.fittingSize.height ?? 0))")
        }
    }
}
