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

    /// Colours for the models of an agent in the token chart: the largest keeps the agent's colour,
    /// the others get their own clearly distinct hues, so shades are never told apart.
    static let claudeModels = [Theme.accent,
                               Color(red: 1.0, green: 0.55, blue: 0.85),     // pink
                               Color(red: 0.62, green: 0.48, blue: 1.0),     // violet
                               Color(red: 0.36, green: 0.65, blue: 1.0)]     // blue
    static let piModels = [Theme.warn,
                           Color(red: 0.5, green: 0.85, blue: 0.55),         // green
                           Color(red: 0.2, green: 0.78, blue: 0.76),         // teal
                           Color(red: 0.76, green: 0.56, blue: 0.4)]         // brown

    static func modelColor(_ agent: AgentKind, _ n: Int) -> Color {
        let colors = agent == .claude ? claudeModels : agent == .pi ? piModels : []
        return colors.indices.contains(n) ? colors[n] : grey
    }
    static let grey = Color(red: 0.56, green: 0.58, blue: 0.61)
    static let ranked: [Color] = [Theme.accent, Theme.warn, light]
}

/// Loads the stored history and works out what the history page shows, off the main thread.
final class DashboardModel: ObservableObject {
    @Published var range: DashRange = .week
    @Published var agents: Set<AgentKind> = [.claude, .pi, .hermes]
    @Published var machine: String? = nil   // nil: every machine; otherwise one machine's key ("" is this Mac)
    @Published var split: TokenSplit = .agent
    @Published private(set) var summary = DashboardSummary()
    @Published private(set) var loaded = false

    /// Every machine there is, so that each keeps its colour when only one is selected.
    var allMachines: [String] = []
    func colors(_ machines: [String]) -> [Color] { machines.map { Dashboard.color($0, machines: allMachines) } }

    var spanText: String {
        switch range {
        case .day: return "the last 24 hours"
        case .week: return "the last 7 days"
        case .month: return "the last 30 days"
        case .quarter: return "the last 90 days"
        case .year: return "the last year"
        case .all: return "everything recorded"
        }
    }

    private let queue = DispatchQueue(label: "aiwatcher.dashboard", qos: .userInitiated)
    private var generation = 0

    /// The machine keys the figures are worked out from: all, or the one selected.
    func keys(store: Store) -> [String] {
        let all = [""] + store.remoteHosts
        guard let machine, all.contains(machine) else { return all }
        return [machine]
    }

    func update(store: Store) {
        generation += 1
        let (mine, range, agents, split) = (generation, self.range, self.agents, self.split)
        let keys = keys(store: store)
        let price = store.electricityPrice
        let machine = keys.count == 1 && !store.remoteHosts.isEmpty ? keys[0] : nil
        allMachines = ([""] + store.remoteHosts).map(DashboardSummary.machineName)
        queue.async { [history = store.history, usage = store.usageHistory] in
            let summary = Self.load(history: history, usage: usage, keys: keys, range: range,
                                    agents: agents, split: split, price: price, machine: machine)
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
                     agents: Set<AgentKind>, split: TokenSplit, price: Double,
                     machine: String? = nil) -> DashboardSummary {
        let now = Date()
        // Everything recorded: the energy overview covers all of it, whatever span the charts show.
        var rows: [String: [HistoryRow]] = [:]
        for key in keys { rows[key] = history.load(key: key, since: .distantPast) }
        return DashboardSummary.make(events: usage.events(), rows: rows, keys: keys, range: range, now: now,
                                     agents: agents, split: split, price: price, machine: machine)
    }
}

// MARK: Window

struct DashboardView: View {
    @ObservedObject var store: Store
    @StateObject private var model = DashboardModel()
    @State private var tab = Tab.live

    enum Tab: String, CaseIterable { case live = "Live", usage = "Usage", energy = "Energy", machines = "Machines" }

    var body: some View {
        VStack(spacing: 0) {
            DashboardBar(store: store, model: model, tab: $tab)
            Rectangle().fill(Theme.faint).frame(height: 1)
            GeometryReader { geo in
                ScrollView {
                    switch tab {
                    case .live:
                        TimelineView(.periodic(from: .now, by: 15)) { context in
                            LivePage(store: store, now: context.date, machine: model.machine, width: geo.size.width)
                        }
                    case .usage: UsagePage(model: model, width: geo.size.width - 32).padding(16)
                    case .energy: EnergyPage(model: model).padding(16)
                    case .machines: MachinesPage(model: model).padding(16)
                    }
                    if tab != .live && !model.loaded {
                        Text("Loading history…").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
        .frame(minWidth: 1200, minHeight: 600)
        .background(GlassBackground().ignoresSafeArea())    // under the title bar too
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
        .onChange(of: model.machine) { _, _ in model.update(store: store) }
        .onChange(of: model.agents) { _, _ in model.update(store: store) }
        .onChange(of: model.split) { _, _ in model.update(store: store) }
        .onChange(of: store.historyVersion) { _, _ in model.update(store: store) }
    }
}

/// Title and page, and the choices that apply to that page.
struct DashboardBar: View {
    @ObservedObject var store: Store
    @ObservedObject var model: DashboardModel
    @Binding var tab: DashboardView.Tab

    var body: some View {
        let allKeys = [""] + store.remoteHosts      // the toggle shows every machine, always
        return HStack(spacing: 12) {
            AppTitle()
            Segments {
                ForEach(DashboardView.Tab.allCases, id: \.self) { t in
                    SegmentButton(title: t.rawValue, selected: tab == t) { tab = t }
                }
            }
            Spacer()
            // Where charts are coloured by machine or agent, these choices double as their legend.
            let byMachine = tab == .energy || tab == .machines
            Segments {
                ForEach(allKeys, id: \.self) { key in
                    let name = DashboardSummary.machineName(key)
                    SegmentButton(title: name,
                                  dot: byMachine ? Dashboard.color(name, machines: allKeys.map(DashboardSummary.machineName)) : nil,
                                  dotOn: model.machine == nil || model.machine == key,
                                  selected: model.machine == key) { model.machine = key }
                }
                SegmentButton(title: "All", selected: model.machine == nil) { model.machine = nil }
            }
            if tab == .usage {
                Segments {
                    ForEach(HistoryRow.agentOrder, id: \.self) { agent in
                        SegmentButton(title: agent.title, dot: Dashboard.color(agent.title),
                                      selected: model.agents.contains(agent)) {
                            if model.agents.contains(agent) { model.agents.remove(agent) } else { model.agents.insert(agent) }
                        }
                    }
                }
            }
            if tab != .live {
                Segments {
                    ForEach(DashRange.allCases) { r in
                        SegmentButton(title: r.rawValue, selected: model.range == r) { model.range = r }
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

/// The dashboard's window: a normal app window. While it is open the app
/// has a Dock icon, so the window can be found again; closing it makes it a menu bar app again.
final class DashboardWindowController: NSObject, NSWindowDelegate {
    static let shared = DashboardWindowController()
    private var window: NSWindow?

    /// The shortcut's action: closes the dashboard when it is in front, otherwise brings it there.
    func toggle(store: Store) {
        DebugHook.log("dashboard: open=\(window != nil) key=\(window?.isKeyWindow ?? false) active=\(NSApp.isActive)")
        if let window, window.isKeyWindow, NSApp.isActive { window.performClose(nil) } else { show(store: store) }
    }

    func show(store: Store) {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            // A normal window, most of the screen; the green button still makes it full screen.
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 949)
            let size = NSSize(width: min(1440, visible.width - 40), height: min(940, visible.height - 40))
            let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height)
            let w = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Agent Watcher"
            // See-through, so the glass has something to blur; the title is in the content already.
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 1200, height: 600)     // the controls fit on one row
            w.collectionBehavior = [.fullScreenPrimary]
            let hosting = NSHostingController(rootView: DashboardView(store: store))
            hosting.sizingOptions = []          // the window keeps its size, not the content's ideal one
            w.contentViewController = hosting
            w.setFrame(frame, display: false)
            w.delegate = self
            window = w
        }
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil                                   // its views stop polling for the live page
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: Usage, energy and machines

/// Cards side by side, all as tall as the tallest.
private struct CardRow<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(alignment: .top, spacing: 12, content: content).fixedSize(horizontal: false, vertical: true)
    }
}

/// How much the agents were used, and on what. Agent colours are those of the agent choice at the top.
struct UsagePage: View {
    @ObservedObject var model: DashboardModel
    let width: CGFloat

    var body: some View {
        let s = model.summary
        let unit = model.range.barUnit
        let per = "per \(model.range.barName)"
        let side = (width - 12) * 0.33
        let agents = [AgentKind.claude, .pi].map(\.title)       // whose session files can be read
        let everyone = HistoryRow.agentOrder.map(\.title)
        VStack(spacing: 12) {
            StatStrip(stats: [
                Stat(title: "Tokens", value: shortTokens(s.billed), note: "+ \(shortTokens(s.cacheRead)) read from cache",
                     info: Info.tokens(span: model.spanText)),
                Stat(title: "Replies", value: shortTokens(s.replies), info: Info.replies(span: model.spanText)),
                Stat(title: "Sessions", value: "\(s.sessions)", info: Info.sessions(span: model.spanText)),
            ])
            CardRow {
                ChartCard(title: "Tokens \(per)", info: Info.tokenChart) {
                    Segments {
                        ForEach(TokenSplit.allCases) { split in
                            SegmentButton(title: split.rawValue, selected: model.split == split) { model.split = split }
                        }
                    }
                } content: {
                    TimeBars(points: s.tokens, order: s.tokenSeries, colors: tokenColors(s), unit: unit,
                             start: s.start, end: s.end, format: { shortTokens(Int($0)) }, legend: model.split != .agent)
                        .frame(minHeight: 240, maxHeight: .infinity)
                }
                ChartCard(title: "Models", info: Info.models) { RankList(items: s.models) }.frame(width: side)
            }
            CardRow {
                ChartCard(title: "Replies \(per)", info: Info.replyChart) {
                    small(s.replyPoints, agents, unit, s) { shortTokens(Int($0)) }
                }
                ChartCard(title: "Sessions \(per)", info: Info.sessionChart) {
                    small(s.sessionPoints, agents, unit, s) { "\(Int($0))" }
                }
                ChartCard(title: "Hours open \(per)", info: Info.running) {
                    small(s.runningPoints, everyone, unit, s, stacked: false) { String(format: $0 < 10 ? "%.1f h" : "%.0f h", $0) }
                }
                ChartCard(title: "Projects", info: Info.projects) { RankList(items: s.projects) }.frame(width: side)
            }
        }
    }

    private func small(_ points: [SeriesPoint], _ order: [String], _ unit: Calendar.Component, _ s: DashboardSummary,
                       stacked: Bool = true, format: @escaping (Double) -> String) -> some View {
        TimeBars(points: points, order: order, colors: order.map { Dashboard.color($0) }, unit: unit,
                 start: s.start, end: s.end, format: format, stacked: stacked, labels: 4, legend: false, axis: { format($0).replacingOccurrences(of: ".0 h", with: " h") })
            .frame(minHeight: 190, maxHeight: .infinity)
    }

    private func tokenColors(_ s: DashboardSummary) -> [Color] {
        if model.split == .model {
            // A model takes its agent's colour; an agent's smaller models get their own distinct hues.
            var seen: [AgentKind: Int] = [:]
            return s.tokenSeries.map { name in
                guard let agent = s.models.first(where: { $0.name == name })?.agent else { return Dashboard.grey }
                let n = seen[agent, default: 0]
                seen[agent] = n + 1
                return Dashboard.modelColor(agent, n)
            }
        }
        return s.tokenSeries.map { Dashboard.color($0) }
    }
}

/// What the machines used and what it cost. Machine colours are those of the machine choice at the top.
struct EnergyPage: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        let s = model.summary
        let o = s.energyOverview
        let chip = s.chipOnly.isEmpty ? "" : "\(s.chipOnly.sorted().joined(separator: ", ")): chip only"
        let year = o.perYear.values.reduce(0, +)
        VStack(spacing: 12) {
            StatStrip(stats: [
                Stat(title: "Energy", value: String(format: s.kWh < 10 ? "%.2f" : "%.1f", s.kWh), unit: "kWh", note: chip,
                     info: Info.energy(span: model.spanText)),
                Stat(title: "Cost", value: String(format: "€%.2f", s.cost), info: Info.cost(span: model.spanText, price: o.price)),
            ] + o.machines.map { name in
                Stat(title: "\(name), average", value: o.averageWatts[name].map { String(format: "%.1f", $0) } ?? "–", unit: "W",
                     info: Info.averageDraw)
            } + [
                Stat(title: "A year at this pace", value: String(format: "€%.0f", year * o.price),
                     note: o.machines.map { "\($0) \(EnergyTable.kWh(o.perYear[$0] ?? 0))" }.joined(separator: ", "),
                     info: Info.year(price: o.price)),
            ])
            CardRow {
                ChartCard(title: "Power", note: chip, info: Info.power) {
                    TimeLines(points: s.power, order: s.machines, colors: model.colors(s.machines),
                              start: s.machineStart, end: s.end, format: { String(format: "%.1f W", $0) },
                              axis: { "\(Int($0)) W" })
                        .frame(height: 230)
                }
                ChartCard(title: "Energy per \(model.range.barName)", note: chip, info: Info.energyChart) {
                    TimeBars(points: s.energy, order: s.machines, colors: model.colors(s.machines), unit: model.range.barUnit,
                             start: s.machineStart, end: s.end, format: { String(format: "%.3f kWh", $0) }, legend: false,
                             axis: { String(format: "%.2f kWh", $0) })
                        .frame(height: 230)
                }
            }
            CardRow {
                ChartCard(title: "Energy and cost so far", info: EnergyTable.info(o)) {
                    if o.since == nil { EmptyNote() } else { EnergyTable(overview: o) }
                }
                ChartCard(title: "Energy per week, last 12 weeks", note: chip, info: Info.weeks) {
                    TimeBars(points: o.weeks, order: o.machines, colors: model.colors(o.machines),
                             unit: .weekOfYear, start: Date().addingTimeInterval(-11 * 7 * 86400), end: Date(),
                             format: { String(format: "%.2f kWh · €%.2f", $0, $0 * o.price) }, labels: 6, legend: false,
                             axis: { String(format: "%.1f kWh", $0) })
                        .frame(minHeight: 200, maxHeight: .infinity)
                }
            }
        }
    }
}

/// CPU, GPU, temperature and memory over time.
struct MachinesPage: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        let s = model.summary
        VStack(spacing: 12) {
            CardRow {
                chart("CPU", Info.cpu, s.cpu, s) { "\(Int($0.rounded()))%" }
                chart("GPU", Info.gpu, s.gpu, s) { "\(Int($0.rounded()))%" }
            }
            CardRow {
                chart("Temperature", Info.temperature, s.temp, s) { "\(Int($0.rounded()))°C" }
                chart("Memory used", Info.memory, s.mem, s) { String(format: "%.0f GB", $0) }
            }
        }
    }

    private func chart(_ title: String, _ info: String, _ points: [SeriesPoint], _ s: DashboardSummary,
                       format: @escaping (Double) -> String) -> some View {
        ChartCard(title: title, info: info) {
            TimeLines(points: points, order: s.machines, colors: model.colors(s.machines),
                      start: s.machineStart, end: s.end, format: format)
                .frame(height: 280)
        }
    }
}

/// What each figure means and how it is worked out, shown when pointing at its info button.
enum Info {
    static func tokens(span: String) -> String {
        """
        Tokens the models processed anew in \(span), for the agents and machines selected at the top: input sent, \
        input written to the prompt cache, and output, added up over every reply.

        Counted from the session files of Claude Code and pi; each reply is counted once. \
        Hermes is not included: its files can't be read.

        The figure below is cache reads: earlier context the model re-read from its cache. They are left out \
        of the main figure because they cost a fraction and would dwarf everything else.
        """
    }

    static func replies(span: String) -> String {
        "Model replies in \(span) by the selected agents (Claude Code and pi). One reply is one answer from the model, including each step of a tool-using turn. Hermes is not included."
    }

    static func sessions(span: String) -> String {
        "Session files with at least one reply in \(span). Each chat counts once, and so does each subagent a chat started, so this is higher than the number of chats you opened."
    }

    static func energy(span: String) -> String {
        """
        Electricity used in \(span) by the machines selected at the top, in kilowatt-hours. Each measured minute \
        counts at the watts measured in it (1 W for a minute is 1/60 Wh).

        Some Macs report the whole machine's power, others the chip only (CPU, GPU and Neural Engine). \
        Chip-only figures leave out memory, SSD, fans and power supply; the whole machine uses more.

        A Mac with the recorder is measured around the clock, others only while Agent Watcher runs.

        Minutes nobody measured count as nothing, so this is a lower bound.
        """
    }

    static func cost(span: String, price: Double) -> String {
        "The energy of \(span) times the electricity price, \(String(format: "€%.2f", price)) per kWh. Change the price in the panel's settings (gear icon). Like the energy, a lower bound."
    }

    static let tokenChart = "Input, cache writes and output per bar; cache reads only when split by type. Split by agent, by type, or by model: up to four models of each selected agent, the rest as Other. Those are the largest, but the newest model always gets a place. An agent's largest model has the agent's colour (Claude red, pi yellow), the others their own. Hover a bar to see each series' exact value." 
    static let replyChart = "Model replies per bar, per agent: the clearest measure of how much each agent was used."
    static let sessionChart = "Sessions (chats and subagents) with at least one reply in the bar's hour, day or week."
    static let running = "Hours in which a process of the agent was open on any watched machine, from the once-a-minute history. Open is not busy: Claude Code uses almost no CPU while it works, so this can't tell the two apart. It is the only measure for Hermes, whose files can't be read."
    static let models = "Every model used in the span by the selected agents, with its tokens (input, cache writes and output) and number of replies. Local models answer with far fewer tokens than Claude, so compare their replies too."
    static let projects = "Tokens per project folder, for the selected agents."
    static let power = "Watts over time, averaged per point. The whole machine where the Mac reports it, otherwise the chip only."
    static let energyChart = "Energy per bar and machine, in kWh. Gaps in the measurements count as nothing."
    static let weeks = "Energy per calendar week over the last 12 weeks, whatever span is chosen above. Hover a bar for its cost."
    static let averageDraw = "Mean watts over the measured minutes of the last 30 days, whatever span is chosen above. The whole machine where the Mac reports it, otherwise the chip only."
    static func year(price: Double) -> String {
        "The energy of the last 30 days (or since the first measurement, if shorter) per day, times 365, at \(String(format: "€%.2f", price)) per kWh. Unmeasured minutes count as nothing, so this is a lower bound."
    }
    static let cpu = "Processor load in percent of all cores, averaged per point."
    static let gpu = "Graphics processor load in percent, averaged per point."
    static let temperature = "The hottest sensor on the chip, in °C, averaged per point."
    static let memory = "Memory in use, in GB, averaged per point: apps, wired and compressed memory, without the file cache."
}

/// A small "i" that explains the figure next to it when pointed at.
struct InfoButton: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11))
            .foregroundStyle(shown ? Theme.text : Theme.dim)
            .contentShape(Rectangle())
            .onHover { shown = $0 }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(text)
                    .font(.system(size: 12))
                    .frame(width: 320, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }
    }
}

struct Stat: Identifiable {
    let title: String
    let value: String
    var unit = ""
    var note = ""
    let info: String
    var id: String { title }
}

/// The page's main figures, side by side in one card.
struct StatStrip: View {
    let stats: [Stat]

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(stats) { stat in
                if stat.id != stats.first?.id { Rectangle().fill(Theme.faint).frame(width: 1) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(stat.title.uppercased()).font(Theme.label()).kerning(1).foregroundStyle(Theme.quiet).lineLimit(1)
                        InfoButton(text: stat.info)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(stat.value).font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                        Text(stat.unit).font(.system(size: 12)).foregroundStyle(Theme.dim)
                        Text(stat.note).font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.leading, 4)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .card()
    }
}

struct ChartCard<Accessory: View, Content: View>: View {
    let title: String
    let note: String            // only what is needed to read the figures; the rest is in `info`
    var info: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(title: String, note: String = "", info: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.note = note; self.info = info; self.accessory = accessory; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title.uppercased()).font(Theme.label()).kerning(1).foregroundStyle(Theme.quiet).lineLimit(1).fixedSize()
                if let info { InfoButton(text: info) }
                Text(note).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
                Spacer()
                accessory()
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
    }
}

extension ChartCard where Accessory == EmptyView {
    init(title: String, note: String = "", info: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, info: info, accessory: { EmptyView() }, content: content)
    }
}

/// A named list with bars scaled to the largest entry.
struct RankList: View {
    let items: [Ranked]
    private let limit = 10
    @State private var showAll = false

    var body: some View {
        let top = items.map(\.value).max() ?? 1
        VStack(spacing: 7) {
            if items.isEmpty { EmptyNote() }
            ForEach(showAll ? items : Array(items.prefix(limit))) { item in
                HStack(spacing: 8) {
                    if let agent = item.agent {
                        Circle().fill(Dashboard.color(agent.title)).frame(width: 6, height: 6).help(agent.title)
                    }
                    // "mlx-community/Qwen…" reads better without its publisher; the full name is a hover away.
                    Text(item.agent == nil ? item.name : (item.name as NSString).lastPathComponent)
                        .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .frame(width: 150, alignment: .leading).help(item.name)
                    Bar(fraction: top > 0 ? item.value / top : 0, color: Dashboard.light, height: 6)
                    Text(shortTokens(Int(item.value))).font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.quiet).frame(width: 40, alignment: .trailing)
                    Text("\(shortTokens(item.replies)) repl.").font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.dim).frame(width: 62, alignment: .trailing)
                }
            }
            if items.count > limit {
                MoreButton(expanded: $showAll, more: "\(items.count - limit) more").frame(maxWidth: .infinity, alignment: .leading)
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
        .background(Color(red: 0.13, green: 0.13, blue: 0.14).opacity(0.94), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
    }
}

extension HoverNote {
    /// The note near the hovered date, kept fully inside the chart's plot area.
    func placed(at date: Date, proxy: ChartProxy, unit: Calendar.Component) -> some View {
        HoverPlacement(note: self, date: date, proxy: proxy, unit: unit)
    }
}

private struct NoteSizeKey: PreferenceKey {
    static var defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

private struct HoverPlacement: View {
    let note: HoverNote
    let date: Date
    let proxy: ChartProxy
    let unit: Calendar.Component
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            if let x = proxy.position(forX: DashboardSummary.barStart(date, unit: unit, calendar: .current)) {
                note
                    .fixedSize()
                    .background(GeometryReader { g in
                        Color.clear.preference(key: NoteSizeKey.self, value: g.size)
                    })
                    .onPreferenceChange(NoteSizeKey.self) { size = $0 }
                    .position(x: min(max(x, size.width / 2 + 4), geo.size.width - size.width / 2 - 4),
                              y: size.height / 2 + 6)
                    .allowsHitTesting(false)
            }
        }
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
    var legend = true           // off where the choices at the top already show the colours
    var axis: ((Double) -> String)? = nil       // shorter than the hover values, if given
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
            }
            .chartForegroundStyleScale(domain: order, range: colors)
            // The last bar is the current hour, day or week: the axis runs to its end, so it fits.
            .chartXScale(domain: DashboardSummary.barStart(start, unit: unit, calendar: .current)...barEnd)
            .chartPlotStyle { $0.clipped() }
            .chartXSelection(value: $hover)
            .chartOverlay { proxy in
                if let slot, !under.isEmpty {
                    HoverNote(title: timeLabel(slot, unit: unit), rows: order.compactMap { name in
                        under.first { $0.series == name }.map {
                            (name, colors[order.firstIndex(of: name) ?? 0], format($0.value))
                        }
                    })
                    .placed(at: slot, proxy: proxy, unit: unit)
                }
            }
            .chartYAxis { valueAxis(axis ?? format) }
            .chartXAxis { barAxis() }
            .chartLegend(legend && order.count > 1 ? .visible : .hidden)
            .chartLegend(position: .top, alignment: .leading, spacing: 6)
        }
    }

    private var barEnd: Date {
        let current = DashboardSummary.barStart(end, unit: unit, calendar: .current)
        return Calendar.current.date(byAdding: unit, value: 1, to: current) ?? end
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
    var axis: ((Double) -> String)? = nil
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
                    ForEach(under) { p in
                        PointMark(x: .value("Time", p.date), y: .value("Value", p.value))
                            .foregroundStyle(by: .value("Series", p.series)).symbolSize(40)
                    }
                }
            }
            .chartForegroundStyleScale(domain: order, range: colors)
            .chartXScale(domain: start...end)
            .chartPlotStyle { $0.clipped() }
            .chartXSelection(value: $hover)
            .chartOverlay { proxy in
                if let at = under.first?.date {
                    HoverNote(title: at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                              rows: under.map { p in
                                  (p.series, colors[order.firstIndex(of: p.series) ?? 0], format(p.value))
                              })
                    .placed(at: at, proxy: proxy, unit: .hour)
                }
            }
            .chartYAxis { valueAxis(axis ?? format) }
            .chartXAxis { timeAxis(until: end.addingTimeInterval(-0.05 * end.timeIntervalSince(start))) }
            .chartLegend(.hidden)       // the machine choice at the top shows the colours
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
        AxisGridLine().foregroundStyle(Color.white.opacity(0.12))
        AxisValueLabel {
            if let v = value.as(Double.self) {
                Text(format(v)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
            }
        }
    }
}

/// No label past `until`: too close to the right edge it would be cut off.
private func timeAxis(until: Date) -> some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 7)) { value in
        AxisGridLine().foregroundStyle(Color.white.opacity(0.07))
        if let date = value.as(Date.self), date <= until {
            AxisValueLabel().font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
        }
    }
}

// MARK: Energy and cost

/// Energy and cost over fixed spans, per machine.
struct EnergyTable: View {
    let overview: EnergyOverview

    var body: some View { table(overview).frame(maxWidth: .infinity, alignment: .leading) }

    private func table(_ o: EnergyOverview) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 28, verticalSpacing: 9) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                ForEach(o.machines, id: \.self) { name in
                    head(name + (o.chipOnly.contains(name) ? " (chip)" : ""))
                }
                head("TOTAL")
                head("COST")
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(o.spans) { span in
                GridRow {
                    Text(span.title).font(.system(size: 11)).foregroundStyle(Theme.quiet)
                    ForEach(o.machines, id: \.self) { name in
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(Self.kWh(span.kWh[name] ?? 0)).font(.system(size: 12, design: .monospaced).monospacedDigit())
                            Text(coverage(span, name)).font(.system(size: 9)).foregroundStyle(Theme.dim)
                        }
                    }
                    Text(Self.kWh(span.total)).font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                    Text(String(format: "€%.2f", span.total * o.price))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                }
            }
        }
    }

    private func head(_ text: String) -> some View {
        Text(text.uppercased()).font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
    }

    static func kWh(_ v: Double) -> String {
        String(format: v < 1 ? "%.3f kWh" : v < 100 ? "%.2f kWh" : "%.0f kWh", v)
    }

    /// How much of the span was measured, e.g. "18 of 24 h measured".
    private func coverage(_ span: EnergyOverview.Span, _ name: String) -> String {
        let measured = span.measuredHours[name] ?? 0
        guard span.hours > 0 else { return "" }
        let share = min(1, measured / span.hours)
        return share > 0.995 ? "all measured" : String(format: "%.0f%% measured", share * 100)
    }

    static func info(_ o: EnergyOverview) -> String {
        let since = o.since.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "not yet"
        return """
        Energy per machine over fixed spans, whatever span the charts above show. "All recorded" starts \
        with the first measurement (\(since)).

        Each measured minute counts at the watts measured in it. "% measured" is how much of the span \
        has measurements: a Mac with the recorder is measured around the clock, others only while \
        Agent Watcher runs. Unmeasured minutes count as nothing, so the figures are lower bounds.

        Where a Mac reports only its chip's power (CPU, GPU and Neural Engine), the whole machine uses more. \
        Cost at \(String(format: "€%.2f", o.price)) per kWh, set in the panel's settings.
        """
    }
}
