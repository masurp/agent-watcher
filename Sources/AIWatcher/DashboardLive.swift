import SwiftUI

/// The dashboard's live page: sessions with the most room, a column per machine beside them.
struct LivePage: View {
    @ObservedObject var store: Store
    var now: Date
    var machine: String? = nil        // nil: every machine; otherwise one machine's key
    var width: CGFloat

    var body: some View {
        let keys = machine.map { [$0] } ?? [""] + store.remoteHosts
        let room = width - 32 - 24 * CGFloat(keys.count)
        let column = min(460, max(330, room * (keys.count == 1 ? 0.36 : 0.255)))
        HStack(alignment: .top, spacing: 24) {
            LiveSessions(store: store, now: now, machine: machine)
                .frame(minWidth: 420, maxWidth: .infinity)
            ForEach(keys, id: \.self) { key in
                MachineColumn(store: store, key: key).frame(width: column)
            }
        }
        .padding(16)
    }
}

private struct ColumnTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Sessions

/// What needs you or is working gets a full row; everything else one line.
private struct LiveSessions: View {
    @ObservedObject var store: Store
    let now: Date
    let machine: String?
    @State private var showOlder = false

    private struct Item: Identifiable {
        let session: Session
        let state: DisplayState
        let place: String
        let clash: String?
        var id: String { session.id }
    }

    var body: some View {
        let items = store.groups(showOlder: showOlder, now: now).groups
            .filter { machine == nil || ($0.host ?? "") == machine }
            .flatMap { g in
                g.sessions.map { Item(session: $0.session, state: $0.state,
                                      place: g.name + (g.host.map { " on \($0)" } ?? ""), clash: g.clash) }
            }
        let active = items.filter { $0.state.needsAttention || $0.state == .working }
            .sorted { ($0.state.rawValue, $1.session.updatedAt) < ($1.state.rawValue, $0.session.updatedAt) }
        let quiet = items.filter { !($0.state.needsAttention || $0.state == .working) }

        VStack(alignment: .leading, spacing: 12) {
            ColumnTitle(text: "Sessions")
            VStack(alignment: .leading, spacing: 2) {
                if active.isEmpty {
                    Text("Nothing is working or waiting for you")
                        .font(.callout).foregroundStyle(Theme.dim).padding(12)
                }
                ForEach(active) { item in
                    SessionRow(session: item.session, state: item.state, now: now,
                               stale: store.isStale(item.session, now: now), animate: store.panelVisible,
                               onEnd: store.canEnd(item.session) ? { store.end([item.session]) } : nil,
                               clash: item.state == .needsLook ? nil : item.clash, place: item.place) { store.open(item.session) }
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()

            VStack(alignment: .leading, spacing: 0) {
                ForEach(quiet) { item in
                    QuietRow(session: item.session, state: item.state, place: item.place, now: now,
                             onEnd: store.canEnd(item.session) ? { store.end([item.session]) } : nil) {
                        store.open(item.session)
                    }
                }
                if machine == nil || machine == "" {
                    OlderBar(store: store, now: now, showOlder: $showOlder)
                }
            }

            if machine == nil || machine == "" {        // both are about this Mac's Claude account
                VStack(alignment: .leading, spacing: 0) {
                    if let limits = store.planLimits { PlanLimitsCard(limits: limits, now: now) }
                    UsageLine(usage: store.usage)
                }
                .padding(.bottom, 8)
                .card()
            }
        }
    }
}

/// An idle session on one line, in columns: title, project, how long, model, context.
private struct QuietRow: View {
    let session: Session
    let state: DisplayState
    let place: String
    let now: Date
    let onEnd: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false
    @State private var confirmEnd = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                StatusIcon(state: state).frame(width: 14, height: 14)
                Text(session.title).font(.system(size: 12))
                    .foregroundStyle(hovering || state == .running ? Theme.text : Theme.quiet)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(place).frame(width: 126, alignment: .leading).truncationMode(.middle)
                Text(age).frame(width: 94, alignment: .leading)
                if hovering, let onEnd {
                    Button(confirmEnd ? "Really end?" : "End") {
                        if confirmEnd { onEnd() }
                        confirmEnd.toggle()
                    }
                    .buttonStyle(.plain).foregroundStyle(confirmEnd ? Theme.accentText : Theme.text)
                    .frame(width: 114, alignment: .trailing)
                    .help("Ends this Claude process. The chat stays in history and can be resumed.")
                } else {
                    HStack(spacing: 8) {
                        Text(session.model ?? "").truncationMode(.middle).frame(width: 76, alignment: .trailing)
                        Text(context).frame(width: 30, alignment: .trailing)
                    }
                    .font(.system(size: 10, design: .monospaced))
                }
            }
            .font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
            .padding(.horizontal, 12).frame(height: 25)
            .background(hovering ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if !$0 { confirmEnd = false } }
        .help([session.title, session.cwd, session.contextTokens.map { "Context: \(shortTokens($0)) tokens" }, session.memoryMB.map { "Memory: \(memoryText($0))" }, session.preview.map { "\n" + $0 }]
            .compactMap { $0 }.joined(separator: "\n"))
    }

    private var age: String {
        let verb = state == .running ? "up" : "idle"
        let since = shortAge(state == .running ? session.startedAt : session.updatedAt, now: now)
        return "\(session.kind.label) · " + (since == "now" ? (state == .running ? "running" : "idle") : "\(verb) \(since)")
    }

    /// Context fill; the token count behind it is in the tooltip.
    private var context: String {
        guard let tokens = session.contextTokens else { return "" }
        guard let window = session.contextWindow, window > 0 else { return shortTokens(tokens) }
        return "\(Int((min(1, Double(tokens) / Double(window)) * 100).rounded()))%"
    }
}

// MARK: Machines

private struct MachineColumn: View {
    @ObservedObject var store: Store
    let key: String

    var body: some View {
        let history = store.metrics[key] ?? []
        let status = store.status[key]
        VStack(spacing: 12) {
            ColumnTitle(text: DashboardSummary.machineName(key))
            if history.isEmpty {
                Text(store.hostErrors[key] == nil ? "Waiting for the first reading…" : "Machine unreachable")
                    .font(.callout).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                MetricStrip(history: history)
                if let memory = status?.memory {
                    MemoryCard(memory: memory, pressure: status?.pressure,
                               swapUsed: status?.swapUsed, swapTotal: status?.swapTotal, narrow: true)
                }
                ProcessesCard(groups: store.processes[key], limit: 5)
                HStack(alignment: .top, spacing: 12) {
                    if let disk = status?.disk { StorageCard(disk: disk) }
                    SystemCard(battery: status?.battery, uptime: status?.uptime)
                }
                .fixedSize(horizontal: false, vertical: true)
                ModelsCard(models: store.models[key] ?? [])
            }
        }
    }
}

/// CPU, GPU, temperature and power next to each other in one card.
private struct MetricStrip: View {
    let history: [MetricSample]

    var body: some View {
        let latest = history.last
        let power = history.last { $0.power != nil }?.power
        let watts = history.map { ($0.date, $0.power?.headline) }
        let peak = watts.compactMap(\.1).max() ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 14) {
                cell("CPU", latest?.cpu.map { "\(Int($0.rounded()))%" }, history.map { ($0.date, $0.cpu) }, 0...100, Theme.accent)
                cell("GPU", latest?.gpu.map { "\(Int($0.rounded()))%" }, history.map { ($0.date, $0.gpu) }, 0...100, Theme.accent)
                cell("TEMP", latest?.temp.map { "\(Int($0.rounded()))°" }, history.map { ($0.date, $0.temp) }, 20...110, Theme.accent)
                cell("POWER", power?.headline.map { Self.watts($0) + " W" }, watts, 0...max(10, peak * 1.2), Theme.warn)
            }
            Text(split(power)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim).lineLimit(1)
        }
        .padding(10)
        .card()
    }

    private func cell(_ title: String, _ value: String?, _ points: [(Date, Double?)],
                      _ range: ClosedRange<Double>, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
            Text(value ?? "–").font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.7)
            LineGraph(points: points, range: range, color: color).frame(height: 26)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func split(_ p: PowerSample?) -> String {
        guard let p else { return "Power needs admin rights, see README" }
        let parts = [("CPU", p.cpu), ("GPU", p.gpu), ("RAM", p.dram)].compactMap { name, w in w.map { "\(name) \(Self.watts($0))" } }
        return (p.isChipOnly ? "Power, chip only: " : "Power: ") + parts.joined(separator: " · ") + " W"
    }

    private static func watts(_ w: Double) -> String { w < 10 ? String(format: "%.1f", w) : "\(Int(w.rounded()))" }
}
