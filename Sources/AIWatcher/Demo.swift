import AppKit
import SwiftUI

/// Invented sessions, machines and history for the README's screenshots. Nothing here is read
/// from this Mac: no session, project, host name, setting or measurement. The two machines are
/// deliberately plain and alike, so the pictures say nothing about anyone's real ones.
enum Demo {
    static let host = "server"

    static func sessions(now: Date) -> [(session: Session, seen: Bool)] {
        func make(_ kind: AgentKind, _ project: String, _ title: String, _ model: String, _ context: Int, _ state: RawState,
                  minutes: Double, host: String? = nil, preview: String? = nil, seen: Bool = true) -> (session: Session, seen: Bool) {
            (Session(host: host, kind: kind, sessionId: title, cwd: "/demo/" + project, project: "/demo/" + project, title: title,
                     model: model, contextTokens: context * 1000, contextWindow: kind == .claude ? 1_000_000 : 128_000, pid: nil,
                     memoryMB: 300, preview: preview, state: state, updatedAt: now.addingTimeInterval(-minutes * 60),
                     startedAt: now.addingTimeInterval(-minutes * 60 - 5400)), seen)
        }
        return [
            make(.claude, "web-shop", "Add a coupon field to checkout", "opus-5-5", 184, .waiting, minutes: 2,
                 preview: "Should an expired coupon show an error, or be ignored silently?"),
            make(.claude, "weather-app", "Fix the time zone bug in forecasts", "sonnet-5-5", 96, .idle, minutes: 6,
                 preview: "Fixed: forecasts now use the city's own time zone. All 42 tests pass.", seen: false),
            make(.claude, "docs-site", "Rewrite the getting started guide", "opus-5-5", 212, .busy, minutes: 4),
            make(.claude, "docs-site", "Check all links", "haiku-5-5", 41, .busy, minutes: 1),
            make(.claude, "budget-tool", "Import bank statements as CSV", "sonnet-5-5", 67, .busy, minutes: 8, host: host),
            make(.pi, "recipe-parser", "Parse ingredient lists", "mistral-7b", 38, .busy, minutes: 3),
            make(.claude, "web-shop", "Speed up the product search", "opus-5-5", 320, .idle, minutes: 48),
            make(.pi, "weather-app", "Name ideas for the new icon set", "mistral-7b", 12, .idle, minutes: 95),
            make(.claude, "game-prototype", "Tune the enemy movement", "sonnet-5-5", 143, .idle, minutes: 160),
        ]
    }

    static func limits(now: Date) -> PlanLimits {
        PlanLimits(fetched: now, items: [
            PlanLimit(id: "a", label: "Session (5 h)", percent: 46, resetsAt: now.addingTimeInterval(2.4 * 3600)),
            PlanLimit(id: "b", label: "Week · all models", percent: 31, resetsAt: now.addingTimeInterval(3.2 * 86400)),
        ])
    }

    static let usage = UsageSummary(fiveHours: TokenTotals(fresh: 1_100_000, output: 140_000, cacheRead: 21_000_000),
                                    today: TokenTotals(fresh: 1_900_000, output: 260_000, cacheRead: 40_000_000),
                                    week: TokenTotals(fresh: 11_000_000, output: 1_400_000, cacheRead: 230_000_000))

    /// Always the same "random" numbers, so the pictures change only when the app does.
    struct Dice: RandomNumberGenerator {
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func metrics(remote: Bool, now: Date) -> [MetricSample] {
        var dice = Dice(state: remote ? 7 : 3)
        return (0..<90).map { i in
            let wave = sin(Double(i) / 11 + (remote ? 2 : 0)) * 0.5 + 0.5
            let load = 12 + wave * 34 + Double.random(in: 0...9, using: &dice)
            return MetricSample(date: now.addingTimeInterval(Double(i - 89) * 10), cpu: load, gpu: 6 + wave * 24,
                                temp: 42 + load / 4, memUsed: 12, memTotal: 24,
                                power: PowerSample(total: 9 + load / 3, soc: nil, cpu: load / 7, gpu: wave * 4, dram: 0.6))
        }
    }

    static func status(remote: Bool) -> MachineStatus {
        MachineStatus(memory: remote ? MemoryBreakdown(app: 7, wired: 3, compressed: 1, cached: 8, free: 5, total: 24, used: 11)
                                     : MemoryBreakdown(app: 9.5, wired: 3.5, compressed: 1.5, cached: 6, free: 3.5, total: 24, used: 14.5),
                      pressure: "normal", swapUsed: 0.2, swapTotal: 2, disk: DiskSpace(total: 500, free: remote ? 260 : 190),
                      battery: nil, uptime: (remote ? 6 : 3) * 86400)
    }

    static func processes(remote: Bool) -> [ProcessGroup] {
        func p(_ name: String, _ gb: Double, _ count: Int = 1, ai: Bool = false) -> ProcessGroup {
            ProcessGroup(name: name, memGB: gb, count: count, ai: ai)
        }
        return remote ? [p("Claude Code", 1.2, 4, ai: true), p("node", 0.9, 3), p("WindowServer", 0.3), p("Finder", 0.1), p("Spotlight", 0.1), p("Dock", 0.1)]
                      : [p("Ollama", 4.4, 2, ai: true), p("Visual Studio Code", 3.1, 12), p("Safari", 2.2, 9), p("Claude Code", 1.6, 6, ai: true), p("Mail", 0.6), p("WindowServer", 0.5), p("Finder", 0.2)]
    }

    static func models(remote: Bool) -> [LocalModel] {
        remote ? [] : [LocalModel(server: "Ollama", name: "mistral-7b", memGB: 4.4, port: 11434)]
    }

    static func summary(now: Date, split: TokenSplit) -> DashboardSummary {
        var dice = Dice()
        var events: [UsageEvent] = [], rows: [String: [HistoryRow]] = [:]
        let projects = ["web-shop", "weather-app", "docs-site", "recipe-parser", "game-prototype", "budget-tool"]
        let models: [(AgentKind, String, Double)] = [(.claude, "claude-opus-5-5", 520_000), (.claude, "claude-sonnet-5-5", 300_000),
                                                     (.claude, "claude-haiku-5-5", 70_000), (.pi, "mistral-7b", 130_000)]
        let today = Calendar.current.startOfDay(for: now)
        for day in 0..<31 {
            let start = Calendar.current.date(byAdding: .day, value: -day, to: today)!
            let weekend = Calendar.current.isDateInWeekend(start)
            for n in 0..<(weekend ? 3 : 11) {
                let (agent, model, size) = models[Int.random(in: 0..<models.count, using: &dice)]
                let tokens = Int(size * Double.random(in: 0.2...1.4, using: &dice))
                let at = start.addingTimeInterval(Double(day == 0 ? 0 : 8 + n % 10) * 3600)
                events.append(UsageEvent(host: agent == .claude && n % 4 == 0 ? host : "", agent: agent, session: "\(day)-\(n)",
                                         project: projects[min(Int.random(in: 0..<6, using: &dice), Int.random(in: 0..<6, using: &dice))],
                                         row: UsageRow(hour: at.timeIntervalSince1970, model: model, input: tokens * 5 / 8, output: tokens / 8,
                                                       cacheRead: tokens * 18, cacheWrite: tokens / 4, messages: 8 + tokens / 9000)))
            }
            for (key, first, hours) in [("", 8, weekend ? 3 : 9), (host, 10, weekend ? 2 : 6)] {
                for minute in stride(from: first * 60, to: (first + hours) * 60, by: 1) {
                    let time = start.timeIntervalSince1970 + Double(minute * 60)
                    guard time < now.timeIntervalSince1970 else { break }
                    let agents: [AgentKind: AgentLoad] = [.claude: AgentLoad(count: 2, cpu: 1)]
                        .merging(key.isEmpty && minute < 60 * (10 + day % 5) ? [.pi: AgentLoad(count: 1, cpu: 1)] : [:]) { a, _ in a }
                    rows[key, default: []].append(HistoryRow(time: time, cpu: 20, watts: 12, agents: agents))
                }
            }
        }
        for key in rows.keys { rows[key]?.sort { $0.time < $1.time } }
        return DashboardSummary.make(events: events, rows: rows, keys: ["", host], range: .month, now: now,
                                     agents: [.claude, .pi, .hermes], split: split, price: 0.30)
    }

    /// Writes panel.jpg, live.jpg and usage.jpg.
    @MainActor static func writeScreenshots(to folder: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let now = Date()
        let store = Store()
        store.showDemo(now: now)
        let model = DashboardModel()
        model.range = .month
        model.split = .model
        model.allMachines = ["", host].map(DashboardSummary.machineName)
        model.show(summary(now: now, split: .model))

        func page(_ tab: DashboardView.Tab, _ content: some View) -> some View {
            VStack(spacing: 0) {
                DashboardBar(store: store, model: model, tab: .constant(tab))
                Rectangle().fill(Theme.faint).frame(height: 1)
                content
            }
            .frame(width: 1440).background(GlassBackground(live: false)).foregroundStyle(Theme.text)
        }
        try write(PanelView(store: store, now: now, scrolls: false), folder + "/panel.jpg")
        try write(page(.live, LivePage(store: store, now: now, width: 1440)), folder + "/live.jpg")
        try write(page(.usage, UsagePage(model: model, width: 1408).padding(16)), folder + "/usage.jpg")
    }

    @MainActor private static func write(_ view: some View, _ path: String) throws {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 1.5
        // Redrawn as plain 8-bit sRGB: smaller, and without this display's colour profile.
        guard let image = renderer.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flat = context.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: flat).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try jpeg.write(to: URL(fileURLWithPath: path))
    }
}
