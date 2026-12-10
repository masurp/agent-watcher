import AppKit
import Charts
import SwiftUI

enum Dashboard {
    /// Series colours follow what a series is, never its position in a chart.
    static func color(_ series: String, machines: [String] = []) -> Color {
        switch series {
        case AgentKind.claude.title, "Output": return Theme.accent
        case AgentKind.pi.title, "Cache write": return Theme.warn
        case AgentKind.hermes.title, "Input": return light
        case "Cache read", DashboardSummary.otherModels: return grey
        default: break
        }
        if let i = machines.firstIndex(of: series) { return [Theme.accent, Theme.warn, light, grey][min(i, 3)] }
        return grey
    }

    static let light = Color(red: 0.79, green: 0.81, blue: 0.84)
    static let grey = Color(red: 0.43, green: 0.45, blue: 0.48)
    static let ranked: [Color] = [Theme.accent, Theme.warn, light]
}

/// Loads the stored history and works out what the history page shows, off the main thread.
final class DashboardModel: ObservableObject {
    @Published var range: DashRange = .week
    @Published var agents: Set<AgentKind> = [.claude, .pi, .hermes]
    @Published var split: TokenSplit = .agent
    @Published private(set) var summary = DashboardSummary()
    @Published private(set) var loaded = false

    private let queue = DispatchQueue(label: "aiwatcher.dashboard", qos: .userInitiated)
    private var generation = 0

    func update(store: Store) {
        generation += 1
        let (mine, range, agents, split) = (generation, self.range, self.agents, self.split)
        let keys = [""] + store.remoteHosts
        let price = store.electricityPrice
        queue.async { [history = store.history, usage = store.usageHistory] in
            let summary = Self.load(history: history, usage: usage, keys: keys, range: range,
                                    agents: agents, split: split, price: price)
            DispatchQueue.main.async {
                guard mine == self.generation else { return }   // a newer choice is on its way
                self.summary = summary
                self.loaded = true
            }
        }
    }

    /// Shows a summary worked out elsewhere (snapshots).
    func show(_ summary: DashboardSummary) {
        self.summary = summary
        loaded = true
    }

    static func load(history: HistoryStore, usage: UsageHistory, keys: [String], range: DashRange,
                     agents: Set<AgentKind>, split: TokenSplit, price: Double) -> DashboardSummary {
        let now = Date()
        // A little more than the span, so the first bar is complete.
        let since = now.addingTimeInterval(-range.seconds - 8 * 86400)
        var rows: [String: [HistoryRow]] = [:]
        for key in keys { rows[key] = history.load(key: key, since: since) }
        return DashboardSummary.make(events: usage.events(), rows: rows, keys: keys, range: range, now: now,
                                     agents: agents, split: split, price: price)
    }
}

// MARK: Window

struct DashboardView: View {
    @ObservedObject var store: Store
    @StateObject private var model = DashboardModel()
    @State private var tab = Tab.live

    enum Tab: String, CaseIterable { case live = "Live", history = "History" }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(Theme.faint).frame(height: 1)
            switch tab {
            case .live:
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    GeometryReader { geo in
                        ScrollView([.horizontal, .vertical]) {
                            LivePage(store: store, now: context.date).frame(minWidth: geo.size.width)
                        }
                    }
                }
            case .history:
                ScrollView { HistoryPage(model: model).padding(16) }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(LinearGradient(colors: [Theme.backgroundTop, Theme.backgroundBottom],
                                   startPoint: .top, endPoint: .bottom))
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        .onAppear {
            store.dashboardLive = tab == .live
            store.syncHistory(usage: true)
            model.update(store: store)
        }
        .onDisappear { store.dashboardLive = false }
        .onChange(of: tab) { _, new in store.dashboardLive = new == .live }
        .onChange(of: model.range) { _, _ in model.update(store: store) }
        .onChange(of: model.agents) { _, _ in model.update(store: store) }
        .onChange(of: model.split) { _, _ in model.update(store: store) }
        .onChange(of: store.historyVersion) { _, _ in model.update(store: store) }
    }

    private var bar: some View {
        HStack(spacing: 14) {
            Text("AI WATCHER")
                .font(.system(size: 14, weight: .heavy, design: .monospaced)).kerning(2)
                .foregroundStyle(Theme.accent)
            HStack(spacing: 6) {
                ForEach(Tab.allCases, id: \.self) { t in
                    PillButton(title: t.rawValue, selected: tab == t) { tab = t }
                }
            }
            Spacer()
            if tab == .history {
                HStack(spacing: 6) {
                    ForEach(HistoryRow.agentOrder, id: \.self) { agent in
                        PillButton(title: agent.title, selected: model.agents.contains(agent),
                                   dot: Dashboard.color(agent.title)) {
                            if model.agents.contains(agent) { model.agents.remove(agent) } else { model.agents.insert(agent) }
                        }
                    }
                }
                Rectangle().fill(Theme.faint).frame(width: 1, height: 18)
                HStack(spacing: 6) {
                    ForEach(DashRange.allCases) { r in
                        PillButton(title: r.rawValue, selected: model.range == r) { model.range = r }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct PillButton: View {
    let title: String
    let selected: Bool
    var dot: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dot { Circle().fill(selected ? dot : Theme.faint).frame(width: 7, height: 7) }
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(selected ? Theme.text : Theme.dim)
            .background(selected ? Color.white.opacity(0.1) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.white.opacity(0.35) : Theme.faint, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The dashboard's window: a normal app window, opened full screen. While it is open the app
/// has a Dock icon, so the window can be found again; closing it makes it a menu bar app again.
final class DashboardWindowController: NSObject, NSWindowDelegate {
    static let shared = DashboardWindowController()
    private var window: NSWindow?

    func show(store: Store) {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let w = NSWindow(contentRect: screen, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "AI Watcher"
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.fullScreenPrimary]
            w.contentViewController = NSHostingController(rootView: DashboardView(store: store))
            w.setFrame(screen, display: false)
            w.delegate = self
            window = w
        }
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !window.styleMask.contains(.fullScreen) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak window] in
                if let window, window.isVisible, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil                                   // its views stop polling for the live page
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: Live

/// The panel's three pages next to each other.
struct LivePage: View {
    @ObservedObject var store: Store
    var now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            column("SESSIONS", .sessions)
            column("THIS MAC", .machine(""))
            ForEach(store.remoteHosts, id: \.self) { host in column(host.uppercased(), .machine(host)) }
        }
        .padding(16)
    }

    private func column(_ title: String, _ page: Page) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Theme.label(11)).kerning(1.5).foregroundStyle(Theme.quiet)
                .padding(.horizontal, 12).padding(.vertical, 10)
            Rectangle().fill(Theme.faint).frame(height: 1)
            PanelView(store: store, now: now, scrolls: false, fixedPage: page)
        }
        .background(Color.white.opacity(0.02), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.faint, lineWidth: 1))
    }
}

// MARK: History

struct HistoryPage: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        let s = model.summary
        let unit = model.range.barUnit
        let per = "per \(model.range.barName)"
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Tile(title: "TOKENS", value: shortTokens(s.billed), note: "+ \(shortTokens(s.cacheRead)) read from cache")
                Tile(title: "REPLIES", value: shortTokens(s.replies), note: "model replies, Claude and pi")
                Tile(title: "SESSIONS", value: "\(s.sessions)", note: "chats and subagents with activity")
                Tile(title: "ENERGY", value: energyText(s.kWh), unit: "kWh",
                     note: s.chipOnly.isEmpty ? "measured minutes only"
                         : "\(s.chipOnly.sorted().joined(separator: ", ")): chip only")
                Tile(title: "COST", value: String(format: "%.2f", s.cost), unit: "€", note: "of that energy")
            }

            ChartCard(title: "TOKENS \(per.uppercased())",
                      note: model.split == .type ? "all four kinds" : "input, cache writes and output; cache reads left out") {
                HStack(spacing: 6) {
                    Text("split by").font(.system(size: 10)).foregroundStyle(Theme.dim)
                    ForEach(TokenSplit.allCases) { split in
                        PillButton(title: split.rawValue, selected: model.split == split) { model.split = split }
                    }
                }
            } content: {
                TimeBars(points: s.tokens, order: s.tokenSeries, colors: tokenColors(s), unit: unit,
                         start: s.start, end: s.end, format: { shortTokens(Int($0)) })
                    .frame(height: 220)
            }

            HStack(alignment: .top, spacing: 12) {
                ChartCard(title: "REPLIES \(per.uppercased())", note: "how much each agent was used") {
                    TimeBars(points: s.replyPoints, order: tokenAgents, colors: tokenAgents.map { Dashboard.color($0) }, unit: unit,
                             start: s.start, end: s.end, format: { shortTokens(Int($0)) }, labels: 5)
                        .frame(height: 170)
                }
                ChartCard(title: "SESSIONS \(per.uppercased())", note: "sessions with at least one reply") {
                    TimeBars(points: s.sessionPoints, order: tokenAgents, colors: tokenAgents.map { Dashboard.color($0) }, unit: unit,
                             start: s.start, end: s.end, format: { "\(Int($0))" }, labels: 5)
                        .frame(height: 170)
                }
                ChartCard(title: "HOURS RUNNING \(per.uppercased())",
                          note: "an agent process was open; the only measure there is for Hermes") {
                    TimeBars(points: s.runningPoints, order: agentSeries, colors: agentColors, unit: unit,
                             start: s.start, end: s.end, format: { String(format: "%.1f h", $0) }, stacked: false, labels: 5)
                        .frame(height: 170)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                ChartCard(title: "TOKENS BY MODEL", note: "largest first") { RankList(items: s.models) }
                ChartCard(title: "TOKENS BY PROJECT", note: "largest first") { RankList(items: s.projects) }
            }

            HStack(alignment: .top, spacing: 12) {
                ChartCard(title: "POWER", note: "watts" + chipNote(s)) {
                    TimeLines(points: s.power, order: s.machines, colors: machineColors(s),
                              start: s.start, end: s.end, format: { String(format: "%.1f W", $0) })
                        .frame(height: 190)
                }
                ChartCard(title: "ENERGY \(per.uppercased())", note: "kWh" + chipNote(s)) {
                    TimeBars(points: s.energy, order: s.machines, colors: machineColors(s), unit: unit,
                             start: s.start, end: s.end, format: { String(format: "%.3f kWh", $0) })
                        .frame(height: 190)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                small("CPU", "percent", s.cpu, s) { "\(Int($0.rounded()))%" }
                small("GPU", "percent", s.gpu, s) { "\(Int($0.rounded()))%" }
            }
            HStack(alignment: .top, spacing: 12) {
                small("TEMPERATURE", "°C, hottest chip sensor", s.temp, s) { "\(Int($0.rounded()))°" }
                small("MEMORY USED", "GB", s.mem, s) { String(format: "%.0f GB", $0) }
            }

            if !model.loaded {
                Text("Loading history…").font(.caption).foregroundStyle(Theme.dim)
            }
        }
    }

    private var agentSeries: [String] { HistoryRow.agentOrder.map(\.title) }
    /// The agents whose session files can be read.
    private var tokenAgents: [String] { [AgentKind.claude, .pi].map(\.title) }
    private var agentColors: [Color] { agentSeries.map { Dashboard.color($0) } }
    private func machineColors(_ s: DashboardSummary) -> [Color] {
        s.machines.map { Dashboard.color($0, machines: s.machines) }
    }

    private func tokenColors(_ s: DashboardSummary) -> [Color] {
        if model.split == .model {
            // The three largest models take the three theme colours; the rest are grey together.
            return s.tokenSeries.enumerated().map { i, name in
                name == DashboardSummary.otherModels ? Dashboard.grey : Dashboard.ranked[min(i, 2)]
            }
        }
        return s.tokenSeries.map { Dashboard.color($0) }
    }

    private func chipNote(_ s: DashboardSummary) -> String {
        s.chipOnly.isEmpty ? "" : " · \(s.chipOnly.sorted().joined(separator: ", ")): chip only"
    }

    private func small(_ title: String, _ note: String, _ points: [SeriesPoint], _ s: DashboardSummary,
                       format: @escaping (Double) -> String) -> some View {
        ChartCard(title: title, note: note) {
            TimeLines(points: points, order: s.machines, colors: machineColors(s),
                      start: s.start, end: s.end, format: format)
                .frame(height: 150)
        }
    }

    private func energyText(_ kWh: Double) -> String {
        String(format: kWh < 10 ? "%.2f" : "%.1f", kWh)
    }
}

struct Tile: View {
    let title: String
    let value: String
    var unit: String? = nil
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                if let unit { Text(unit).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.dim) }
            }
            Text(note).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
    }
}

struct ChartCard<Accessory: View, Content: View>: View {
    let title: String
    let note: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(title: String, note: String, @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.note = note; self.accessory = accessory; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.label()).kerning(1).foregroundStyle(Theme.quiet)
                Text(note).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
                Spacer()
                accessory()
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
    }
}

extension ChartCard where Accessory == EmptyView {
    init(title: String, note: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, accessory: { EmptyView() }, content: content)
    }
}

/// A named list with bars scaled to the largest entry.
struct RankList: View {
    let items: [Ranked]

    var body: some View {
        let top = items.map(\.value).max() ?? 1
        VStack(spacing: 7) {
            if items.isEmpty { EmptyNote() }
            ForEach(items) { item in
                HStack(spacing: 10) {
                    Text(item.name).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .frame(width: 190, alignment: .leading)
                    Bar(fraction: item.value / top, color: Dashboard.light, height: 6)
                    Text(shortTokens(Int(item.value))).font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.quiet).frame(width: 52, alignment: .trailing)
                }
            }
        }
    }
}

struct EmptyNote: View {
    var body: some View {
        Text("Nothing recorded in this period")
            .font(.caption).foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, minHeight: 60)
    }
}

// MARK: Charts

/// The values under the pointer, listed with their series.
struct HoverNote: View {
    let title: String
    let rows: [(name: String, color: Color, value: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.quiet)
            ForEach(rows, id: \.name) { row in
                HStack(spacing: 5) {
                    Circle().fill(row.color).frame(width: 6, height: 6)
                    Text(row.name).font(.system(size: 10)).foregroundStyle(Theme.quiet)
                    Spacer(minLength: 8)
                    Text(row.value).font(.system(size: 10, design: .monospaced).monospacedDigit())
                }
            }
        }
        .padding(7)
        .fixedSize()
        .background(Color(red: 0.13, green: 0.13, blue: 0.14), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
    }
}

private func timeLabel(_ date: Date, unit: Calendar.Component) -> String {
    switch unit {
    case .hour: return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    case .day: return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    default: return "Week of " + date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// Bars over time, one per hour, day or week, stacked (or side by side) by series.
struct TimeBars: View {
    let points: [SeriesPoint]
    let order: [String]
    let colors: [Color]
    let unit: Calendar.Component
    let start: Date
    let end: Date
    let format: (Double) -> String
    var stacked = true
    var labels = 10             // about how many dates fit under the chart
    @State private var hover: Date?

    var body: some View {
        if points.isEmpty {
            EmptyNote()
        } else {
            let slot = hover.map { DashboardSummary.barStart($0, unit: unit, calendar: .current) }
            let under = points.filter { $0.date == slot }
            Chart {
                ForEach(points) { p in
                    BarMark(x: .value("Time", p.date, unit: unit), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Series", p.series))
                        .position(by: .value("Series", stacked ? "" : p.series))
                        .cornerRadius(2)
                        .opacity(slot == nil || p.date == slot ? 1 : 0.45)
                }
                if let slot, !under.isEmpty {
                    RuleMark(x: .value("Time", slot, unit: unit))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            HoverNote(title: timeLabel(slot, unit: unit), rows: order.compactMap { name in
                                under.first { $0.series == name }.map {
                                    (name, colors[order.firstIndex(of: name) ?? 0], format($0.value))
                                }
                            })
                        }
                }
            }
            .chartForegroundStyleScale(domain: order, range: colors)
            .chartXScale(domain: DashboardSummary.barStart(start, unit: unit, calendar: .current)...end)
            .chartXSelection(value: $hover)
            .chartYAxis { valueAxis(format) }
            .chartXAxis { barAxis() }
            .chartLegend(order.count > 1 ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
        }
    }

    /// A label under the middle of every bar, or every few bars when there are many.
    private func barAxis() -> some AxisContent {
        let width: Double = unit == .hour ? 3600 : unit == .day ? 86400 : 7 * 86400
        let step = max(1, Int((end.timeIntervalSince(start) / width / Double(labels)).rounded(.up)))
        return AxisMarks(values: .stride(by: unit, count: step)) { _ in
            AxisValueLabel(format: unit == .hour ? .dateTime.hour() : .dateTime.day().month(.abbreviated), centered: true)
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
        }
    }
}

/// Lines over time, one per series, broken where nothing was measured.
struct TimeLines: View {
    let points: [SeriesPoint]
    let order: [String]
    let colors: [Color]
    let start: Date
    let end: Date
    let format: (Double) -> String
    @State private var hover: Date?

    var body: some View {
        if points.isEmpty {
            EmptyNote()
        } else {
            let under = nearest()
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Value", p.value),
                             series: .value("Stretch", "\(p.series)#\(p.segment)"))
                        .foregroundStyle(by: .value("Series", p.series))
                        .lineStyle(StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                }
                if let at = under.first?.date {
                    RuleMark(x: .value("Time", at))
                        .foregroundStyle(Color.white.opacity(0.25)).lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            HoverNote(title: at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                                      rows: under.map { p in
                                          (p.series, colors[order.firstIndex(of: p.series) ?? 0], format(p.value))
                                      })
                        }
                    ForEach(under) { p in
                        PointMark(x: .value("Time", p.date), y: .value("Value", p.value))
                            .foregroundStyle(by: .value("Series", p.series)).symbolSize(40)
                    }
                }
            }
            .chartForegroundStyleScale(domain: order, range: colors)
            .chartXScale(domain: start...end)
            .chartXSelection(value: $hover)
            .chartYAxis { valueAxis(format) }
            .chartXAxis { timeAxis() }
            .chartLegend(order.count > 1 ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
        }
    }

    /// Each series' point closest to the pointer, all taken at the time of the closest one.
    private func nearest() -> [SeriesPoint] {
        guard let hover else { return [] }
        guard let at = points.min(by: { abs($0.date.timeIntervalSince(hover)) < abs($1.date.timeIntervalSince(hover)) })?.date
        else { return [] }
        return order.compactMap { name in points.first { $0.series == name && $0.date == at } }
    }
}

private func valueAxis(_ format: @escaping (Double) -> String) -> some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(Color.white.opacity(0.07))
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text(format(v)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
            }
        }
    }
}

private func timeAxis() -> some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 7)) { _ in
        AxisGridLine().foregroundStyle(Color.white.opacity(0.04))
        AxisValueLabel().font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
    }
}
