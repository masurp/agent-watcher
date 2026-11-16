import AppKit
import SwiftUI

struct AIWatcherApp: App {
    @StateObject private var store: Store = {
        let s = Store()
        s.start()
        return s
    }()

    var body: some Scene {
        MenuBarExtra {
            ContentView(store: store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

// Debug entry points:
//   --dump             print every detected session and exit
//   --snapshot <png> [host]   render the panel offscreen and exit; with a host
//                             ("local" or an ssh host) render that machine page
let arguments = CommandLine.arguments
if arguments.contains("--dump") {
    let store = Store()
    store.loadOnce()
    for s in store.sessions.sorted(by: { $0.updatedAt > $1.updatedAt }) {
        let context = s.contextTokens.map { "\($0)/\(s.contextWindow.map(String.init) ?? "?")" } ?? "-"
        let cols = [s.host ?? "local", s.kind.rawValue, s.model ?? "-", context, "\(store.displayState(s))",
                    s.memoryMB.map { "\($0)MB" } ?? "-", String((s.preview ?? "-").prefix(70)),
                    shortAge(s.updatedAt, now: Date()), (s.project as NSString).lastPathComponent, s.title]
        print(cols.joined(separator: "\t"))
    }
    for (host, error) in store.hostErrors { print("ERROR \(host): \(error)") }
    for (key, found) in store.models {
        for m in found { print("MODEL \(key.isEmpty ? "local" : key): \(m.server) \(m.name ?? "-") \(m.memGB ?? -1) GB port \(m.port ?? 0)") }
    }
    for (label, t) in [("5h", store.usage.fiveHours), ("today", store.usage.today), ("7d", store.usage.week)] {
        print("USAGE \(label): input \(t.fresh) output \(t.output) cacheRead \(t.cacheRead)")
    }
    exit(0)
} else if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    MainActor.assumeIsolated {
        let store = Store()
        store.loadOnce()
        if i + 2 < arguments.count, !arguments[i + 2].hasPrefix("--") {
            store.page = .machine(arguments[i + 2] == "local" ? "" : arguments[i + 2])
        }
        let renderer = ImageRenderer(content:
            PanelView(store: store, now: Date(), scrolls: false, showOlder: arguments.contains("--older"))
                .environment(\.colorScheme, .dark))
        renderer.scale = 2
        if let tiff = renderer.nsImage?.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: arguments[i + 1]))
        }
    }
    exit(0)
} else {
    AIWatcherApp.main()
}
