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
    /// the second gets its own clearly distinct hue, so shades are never told apart.
    static let claudeSecond = Color(red: 1.0, green: 0.55, blue: 0.85)    // pink
    static let piSecond = Color(red: 0.5, green: 0.85, blue: 0.55)       // green

    static func modelColor(_ agent: AgentKind, _ n: Int) -> Color {
        switch (agent, n) {
        case (.claude, 0): return Theme.accent
        case (.claude, 1): return claudeSecond
        case (.pi, 0): return Theme.warn
        case (.pi, 1): return piSecond
        default: return grey
        }
    }
    static let grey = Color(red: 0.43, green: 0.45, blue: 0.48)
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
        // Everything recorded: the energy overview covers all of it, whatever span the charts show.
        var rows: [String: [HistoryRow]] = [:]
        for key in keys { rows[key] = history.load(key: key, since: .distantPast) }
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
                            LivePage(store: store, now: context.date, machine: model.machine)
                                .frame(minWidth: geo.size.width)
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
        .onChange(of: model.machine) { _, _ in model.update(store: store) }
        .onChange(of: model.agents) { _, _ in model.update(store: store) }
        .onChange(of: model.split) { _, _ in model.update(store: store) }
        .onChange(of: store.historyVersion) { _, _ in model.update(store: store) }
    }

    private var bar: some View {
        let allKeys = [""] + store.remoteHosts      // the toggle shows every machine, always
        return HStack(spacing: 14) {
            HStack(spacing: 9) {
                SessionRowsMark().frame(width: 26, height: 26)
                Text("AGENT WATCHER")
                    .font(.system(size: 18, weight: .heavy, design: .monospaced)).kerning(2)
                    .foregroundStyle(Theme.accent)
            }
            HStack(spacing: 6) {
                ForEach(Tab.allCases, id: \.self) { t in
                    PillButton(title: t.rawValue, selected: tab == t) { tab = t }
                }
            }
            Spacer()
            Text("MACHINES").font(Theme.label(9)).kerning(1).foregroundStyle(Theme.quiet)
            HStack(spacing: 6) {
                ForEach(allKeys, id: \.self) { key in
                    PillButton(title: DashboardSummary.machineName(key), selected: model.machine == key) {
                        model.machine = key
                    }
                }
                PillButton(title: "All", selected: model.machine == nil) { model.machine = nil }
            }
            Rectangle().fill(Theme.faint).frame(width: 1, height: 18)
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
            // A normal window, most of the screen; the green button still makes it full screen.
            let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 949)
            let size = NSSize(width: min(1440, visible.width - 40), height: min(940, visible.height - 40))
            let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                               width: size.width, height: size.height)
            let w = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "Agent Watcher"
            w.isReleasedWhenClosed = false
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

// MARK: Live

/// The panel's three pages next to each other.
struct LivePage: View {
    @ObservedObject var store: Store
    var now: Date
    var machine: String? = nil        // nil: every machine; otherwise one machine's key

    var body: some View {
        let keys = machine.map { [$0] } ?? [""] + store.remoteHosts
        HStack(alignment: .top, spacing: 16) {
            if machine == nil { column("SESSIONS", .sessions) }
            ForEach(keys, id: \.self) { key in
                column(key.isEmpty ? "THIS MAC" : key.uppercased(), .machine(key))
            }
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
                Tile(title: "TOKENS", value: shortTokens(s.billed), note: "+ \(shortTokens(s.cacheRead)) read from cache",
                     info: Info.tokens(span: spanText))
                Tile(title: "REPLIES", value: shortTokens(s.replies), note: "model replies, Claude and pi",
                     info: Info.replies(span: spanText))
                Tile(title: "SESSIONS", value: "\(s.sessions)", note: "chats and subagents with activity",
                     info: Info.sessions(span: spanText))
                Tile(title: "ENERGY", value: energyText(s.kWh), unit: "kWh",
                     note: s.chipOnly.isEmpty ? "measured minutes only"
                         : "\(s.chipOnly.sorted().joined(separator: ", ")): chip only",
                     info: Info.energy(span: spanText))
                Tile(title: "COST", value: String(format: "%.2f", s.cost), unit: "€", note: "of that energy",
                     info: Info.cost(span: spanText, price: s.energyOverview.price))
            }

            ChartCard(title: "TOKENS \(per.uppercased())",
                      note: model.split == .type ? "all four kinds" : "input, cache writes and output; cache reads left out",
                      info: Info.tokenChart) {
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
                ChartCard(title: "REPLIES \(per.uppercased())", note: "how much each agent was used", info: Info.replyChart) {
                    TimeBars(points: s.replyPoints, order: tokenAgents, colors: tokenAgents.map { Dashboard.color($0) }, unit: unit,
                             start: s.start, end: s.end, format: { shortTokens(Int($0)) }, labels: 5)
                        .frame(height: 170)
                }
                ChartCard(title: "SESSIONS \(per.uppercased())", note: "sessions with at least one reply", info: Info.sessionChart) {
                    TimeBars(points: s.sessionPoints, order: tokenAgents, colors: tokenAgents.map { Dashboard.color($0) }, unit: unit,
                             start: s.start, end: s.end, format: { "\(Int($0))" }, labels: 5)
                        .frame(height: 170)
                }
                ChartCard(title: "HOURS RUNNING \(per.uppercased())", note: "an agent process was open",
                          info: Info.running) {
                    TimeBars(points: s.runningPoints, order: agentSeries, colors: agentColors, unit: unit,
                             start: s.start, end: s.end, format: { String(format: "%.1f h", $0) }, stacked: false, labels: 5)
                        .frame(height: 170)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                ChartCard(title: "TOKENS BY MODEL", note: "every model used, largest first", info: Info.models) {
                    RankList(items: s.models)
                }
                ChartCard(title: "TOKENS BY PROJECT", note: "largest first", info: Info.projects) { RankList(items: s.projects) }
            }

            HStack(alignment: .top, spacing: 12) {
                ChartCard(title: "POWER", note: "watts" + chipNote(s), info: Info.power) {
                    TimeLines(points: s.power, order: s.machines, colors: machineColors(s),
                              start: s.machineStart, end: s.end, format: { String(format: "%.1f W", $0) })
                        .frame(height: 190)
                }
                ChartCard(title: "ENERGY \(per.uppercased())", note: "kWh" + chipNote(s), info: Info.energyChart) {
                    TimeBars(points: s.energy, order: s.machines, colors: machineColors(s), unit: unit,
                             start: s.start, end: s.end, format: { String(format: "%.3f kWh", $0) })
                        .frame(height: 190)
                }
            }

            EnergySection(overview: s.energyOverview)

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

    private func chipNote(_ s: DashboardSummary) -> String {
        s.chipOnly.isEmpty ? "" : " · \(s.chipOnly.sorted().joined(separator: ", ")): chip only"
    }

    private func small(_ title: String, _ note: String, _ points: [SeriesPoint], _ s: DashboardSummary,
                       format: @escaping (Double) -> String) -> some View {
        ChartCard(title: title, note: note) {
            TimeLines(points: points, order: s.machines, colors: machineColors(s),
                      start: s.machineStart, end: s.end, format: format)
                .frame(height: 150)
        }
    }

    private func energyText(_ kWh: Double) -> String {
        String(format: kWh < 10 ? "%.2f" : "%.1f", kWh)
    }

    private var spanText: String {
        switch model.range {
        case .day: return "the last 24 hours"
        case .week: return "the last 7 days"
        case .month: return "the last 30 days"
        case .quarter: return "the last 90 days"
        case .year: return "the last year"
        case .all: return "everything recorded"
        }
    }
}

/// What each figure means and how it is worked out, shown when pointing at its info button.
enum Info {
    static func tokens(span: String) -> String {
        """
        Tokens the models processed anew in \(span), for the agents selected at the top: input sent, \
        input written to the prompt cache, and output, added up over every reply.

        Counted from the session files of Claude Code and pi on both machines; each reply is counted once. \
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
        Electricity used in \(span) by both machines together, in kilowatt-hours. Each measured minute \
        counts at the watts measured in it (1 W for a minute is 1/60 Wh).

        MacBook: the whole machine, measured only while Agent Watcher runs on it.
        Studio: the chip only (CPU, GPU and Neural Engine), recorded every minute around the clock. \
        Memory, SSD, fans and power supply are not included; the whole machine uses more.

        Minutes nobody measured count as nothing, so this is a lower bound. The agent filter does not change it.
        """
    }

    static func cost(span: String, price: Double) -> String {
        "The energy of \(span) times the electricity price, \(String(format: "€%.2f", price)) per kWh. Change the price in the panel's settings (gear icon). Like the energy, a lower bound."
    }

    static let tokenChart = "The token figure above, per bar. Split by agent, by kind (cache reads included), or by model: the two largest models of each selected agent, the rest as Other. A model keeps its agent's colour (Claude red, pi yellow); each agent's smaller model gets its own hue (Claude's pink, pi's green). Hover a bar to see each series' exact value." 
    static let replyChart = "Model replies per bar, per agent: the clearest measure of how much each agent was used."
    static let sessionChart = "Sessions (chats and subagents) with at least one reply in the bar's hour, day or week."
    static let running = "Hours in which a process of the agent was open on either machine, from the once-a-minute history. Open is not busy: Claude Code uses almost no CPU while it works, so this can't tell the two apart. It is the only measure for Hermes, whose files can't be read."
    static let models = "Every model used in the span by the selected agents, with its tokens (input, cache writes and output) and number of replies. Local models answer with far fewer tokens than Claude, so compare their replies too."
    static let projects = "Tokens per project folder, for the selected agents."
    static let power = "Watts over time, averaged per point. MacBook: the whole machine, while Agent Watcher runs. Studio: the chip only."
    static let energyChart = "Energy per bar and machine, in kWh. Gaps in the measurements count as nothing."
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

struct Tile: View {
    let title: String
    let value: String
    var unit: String? = nil
    let note: String
    var info: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(title).font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                if let info { InfoButton(text: info) }
            }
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
    var info: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(title: String, note: String, info: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.note = note; self.info = info; self.accessory = accessory; self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Theme.label()).kerning(1).foregroundStyle(Theme.quiet)
                if let info { InfoButton(text: info) }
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
    init(title: String, note: String, info: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, info: info, accessory: { EmptyView() }, content: content)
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
                    if let agent = item.agent {
                        Circle().fill(Dashboard.color(agent.title)).frame(width: 6, height: 6).help(agent.title)
                    }
                    Text(item.name).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .frame(width: 210, alignment: .leading)
                    Bar(fraction: top > 0 ? item.value / top : 0, color: Dashboard.light, height: 6)
                    Text(shortTokens(Int(item.value))).font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.quiet).frame(width: 52, alignment: .trailing)
                    Text("\(shortTokens(item.replies)) repl.").font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.dim).frame(width: 62, alignment: .trailing)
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
            .chartYAxis { valueAxis(format) }
            .chartXAxis { barAxis() }
            .chartLegend(order.count > 1 ? .visible : .hidden)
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

// MARK: Energy and cost

/// Energy and cost over fixed spans, per machine, with weekly totals and the yearly pace.
struct EnergySection: View {
    let overview: EnergyOverview

    var body: some View {
        let o = overview
        ChartCard(title: "ENERGY AND COST", note: "fixed spans, independent of the span chosen above",
                  info: EnergySection.info(o)) {
            if o.since == nil {
                EmptyNote()
            } else {
                HStack(alignment: .top, spacing: 24) {
                    table(o).frame(minWidth: 520)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PER WEEK").font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
                        TimeBars(points: o.weeks, order: o.machines,
                                 colors: o.machines.map { Dashboard.color($0, machines: o.machines) },
                                 unit: .weekOfYear, start: Date().addingTimeInterval(-11 * 7 * 86400), end: Date(),
                                 format: { String(format: "%.2f kWh · €%.2f", $0, $0 * o.price) }, labels: 6)
                            .frame(height: 170)
                    }
                }
            }
        }
    }

    private func table(_ o: EnergyOverview) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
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
                            Text(kWh(span.kWh[name] ?? 0)).font(.system(size: 12, design: .monospaced).monospacedDigit())
                            Text(coverage(span, name)).font(.system(size: 9)).foregroundStyle(Theme.dim)
                        }
                    }
                    Text(kWh(span.total)).font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                    Text(String(format: "€%.2f", span.total * o.price))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                }
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            GridRow {
                Text("Average draw").font(.system(size: 11)).foregroundStyle(Theme.quiet)
                ForEach(o.machines, id: \.self) { name in
                    Text(o.averageWatts[name].map { String(format: "%.1f W", $0) } ?? "–")
                        .font(.system(size: 12, design: .monospaced).monospacedDigit())
                }
                Text(""); Text("")
            }
            GridRow {
                Text("A year at this pace").font(.system(size: 11)).foregroundStyle(Theme.quiet)
                ForEach(o.machines, id: \.self) { name in
                    Text(o.perYear[name].map(kWh) ?? "–").font(.system(size: 12, design: .monospaced).monospacedDigit())
                }
                let year = o.perYear.values.reduce(0, +)
                Text(kWh(year)).font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                Text(String(format: "€%.0f", year * o.price))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(Theme.warn)
            }
        }
    }

    private func head(_ text: String) -> some View {
        Text(text.uppercased()).font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
    }

    private func kWh(_ v: Double) -> String {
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
        has measurements: the MacBook is measured only while Agent Watcher runs on it, the Studio around \
        the clock by its recorder. Unmeasured minutes count as nothing, so the figures are lower bounds.

        Studio figures are the chip only (CPU, GPU and Neural Engine), not the whole machine.

        Average draw: mean watts over the measured minutes of the last 30 days. A year at this pace: \
        energy of the last 30 days (or since the first measurement, if shorter) per day, times 365. \
        Cost at \(String(format: "€%.2f", o.price)) per kWh, set in the panel's settings.
        """
    }
}
