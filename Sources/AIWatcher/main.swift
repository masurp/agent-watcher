import AppKit
import SwiftUI

struct AIWatcherApp: App {
    @StateObject private var store: Store = {
        let s = Store()
        s.start()
        DebugHook.start(store: s)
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
//   --make-iconset <dir>   write the app icon's PNGs for iconutil and exit
//   --demo-screenshots <dir>   draw the README's pictures from invented data and exit
//   --dump             print every detected session and exit
//   --snapshot <png> [host]   render the panel offscreen and exit; with a host
//                             ("local" or an ssh host) render that machine page
//   --pin-check        show that a pinned panel keeps its corner through resizes and moves
//   --sync             fetch recorder history and scan token use once, then exit
//   --snapshot-dashboard <png> [live|usage|energy|machines] [24h|7d|30d|90d|1y|All] [agent|type|model]
//                             render a dashboard page offscreen from the stored history
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--make-iconset"), i + 1 < arguments.count {
    // build.sh turns this into AppIcon.icns
    MainActor.assumeIsolated {
        do { try Brand.writeIconset(to: arguments[i + 1]) } catch { print("iconset: \(error)"); exit(1) }
    }
    exit(0)
} else if let i = arguments.firstIndex(of: "--demo-screenshots"), i + 1 < arguments.count {
    MainActor.assumeIsolated {
        do { try Demo.writeScreenshots(to: arguments[i + 1]) } catch { print("screenshots: \(error)"); exit(1) }
    }
    exit(0)
} else if arguments.contains("--dump") {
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
} else if arguments.contains("--pin-check") {
    // Resizes and moves a stand-in panel every way AppKit might; each line should show the
    // same top-right corner.
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 400, height: 300),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        func report(_ what: String) {
            print(what, "top-right:", Int(panel.frame.maxX), Int(panel.frame.maxY), "height:", Int(panel.frame.height))
        }
        report("before pinning         ")
        FramePin.install(on: panel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        report("pinned                 ")
        panel.setFrame(NSRect(x: 700, y: 200, width: 400, height: 760), display: false, animate: true)
        report("animated resize to 760 ")
        panel.setFrame(NSRect(x: 100, y: 500, width: 400, height: 240), display: false)
        report("resize to 240          ")
        panel.setContentSize(NSSize(width: 400, height: 520))
        report("content size 520       ")
        panel.setFrameOrigin(NSPoint(x: 50, y: 50))
        report("moved by origin        ")
        panel.setFrameTopLeftPoint(NSPoint(x: 200, y: 400))
        report("moved by top-left      ")
        if let visible = NSScreen.main?.visibleFrame { print("screen usable area: right", Int(visible.maxX), "top", Int(visible.maxY)) }
    }
    exit(0)
} else if arguments.contains("--sync") {
    // Bring the stored history up to date once: recorder files of the hosts, and token use.
    let store = Store()
    for host in store.remoteHosts { print("recorder on \(host):", store.history.fetch(host: host) ? "fetched" : "none") }
    store.usageHistory.refresh(host: nil)
    store.remoteHosts.forEach { store.usageHistory.refresh(host: $0) }
    print("token history:", store.usageHistory.events().count, "rows in", store.history.folder.path)
    exit(0)
} else if let i = arguments.firstIndex(of: "--snapshot-dashboard"), i + 1 < arguments.count {
    MainActor.assumeIsolated {
        let store = Store()
        let rest = Set(arguments[(i + 2)...])
        let content: AnyView
        let model = DashboardModel()
        let tab = DashboardView.Tab.allCases.first { rest.contains($0.rawValue.lowercased()) } ?? .usage
        if tab == .live {
            store.loadOnce()
            content = AnyView(LivePage(store: store, now: Date(), width: 1440).frame(width: 1440))
        } else {
            model.range = DashRange.allCases.first { rest.contains($0.rawValue.replacingOccurrences(of: " ", with: "")) } ?? .week
            model.split = TokenSplit.allCases.first { rest.contains($0.rawValue.lowercased()) } ?? .agent
            let keys = [""] + store.remoteHosts
            model.allMachines = keys.map(DashboardSummary.machineName)
            model.show(DashboardModel.load(history: store.history, usage: store.usageHistory,
                                           keys: keys, range: model.range, agents: model.agents, split: model.split,
                                           price: store.electricityPrice))
            let page: AnyView = tab == .energy ? AnyView(EnergyPage(model: model))
                : tab == .machines ? AnyView(MachinesPage(model: model)) : AnyView(UsagePage(model: model, width: 1408))
            content = AnyView(page.padding(16).frame(width: 1440))
        }
        let renderer = ImageRenderer(content: VStack(spacing: 0) {
            DashboardBar(store: store, model: model, tab: .constant(tab))
            Rectangle().fill(Theme.faint).frame(height: 1)
            content
        }
            .background(GlassBackground(live: false)).foregroundStyle(Theme.text).environment(\.colorScheme, .dark))
        renderer.scale = 1.5
        if let tiff = renderer.nsImage?.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: arguments[i + 1]))
        }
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
