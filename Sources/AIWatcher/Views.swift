import ServiceManagement
import SwiftUI

// MARK: Theme

/// Red on near-black. Colour is reserved for what needs attention; everything else is grey.
enum Theme {
    static let backgroundTop = Color(red: 0.05, green: 0.05, blue: 0.055)
    static let backgroundBottom = Color(red: 0.085, green: 0.085, blue: 0.09)
    static let accent = Color(red: 0.95, green: 0.22, blue: 0.24)
    static let warn = Color(red: 1.0, green: 0.7, blue: 0.25)
    static let text = Color.white.opacity(0.92)
    static let quiet = Color.white.opacity(0.68)
    static let dim = Color.white.opacity(0.45)
    static let idle = Color.white.opacity(0.3)
    static let faint = Color.white.opacity(0.1)

    static func color(for state: DisplayState) -> Color {
        switch state {
        case .working: return accent
        case .needsLook: return warn
        case .needsInput: return warn
        case .running: return quiet
        case .idle: return idle
        }
    }

    static func label(_ size: CGFloat = 10) -> Font {
        .system(size: size, weight: .bold, design: .monospaced)
    }
}

extension View {
    func glow(_ color: Color, radius: CGFloat = 4) -> some View {
        shadow(color: color.opacity(0.45), radius: radius)
    }

    func card() -> some View {
        background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }
}

func memoryText(_ mb: Int) -> String {
    mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
}

// MARK: Panel

struct ContentView: View {
    @ObservedObject var store: Store

    var body: some View {
        // Re-render periodically so relative times stay current.
        TimelineView(.periodic(from: .now, by: 15)) { context in
            PanelView(store: store, now: context.date)
        }
        .onAppear { store.panelVisible = true }
        .onDisappear { store.panelVisible = false }
        // The panel's views outlive its window, so closing is detected from the window itself.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.panelVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            store.panelVisible = false
        }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    var now: Date
    var scrolls = true

    @State var showOlder = false
    @State private var showSettings = false
    @State private var confirmEndAll = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.faint).frame(height: 1)
            switch store.page {
            case .sessions: sessionsPage
            case .machine(let key): MachinePage(store: store, key: key)
            }
            Rectangle().fill(Theme.faint).frame(height: 1)
            footer
        }
        .frame(width: 400)
        .background(
            LinearGradient(colors: [Theme.backgroundTop, Theme.backgroundBottom],
                           startPoint: .top, endPoint: .bottom))
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("AI WATCHER")
                    .font(.system(size: 14, weight: .heavy, design: .monospaced)).kerning(2)
                    .foregroundStyle(Theme.accent)
                Spacer()
                if store.attentionCount > 0 {
                    Chip(text: "\(store.attentionCount) to look at", color: Theme.warn)
                }
                if store.workingCount > 0 {
                    Chip(text: "\(store.workingCount) working", color: Theme.accent)
                }
                if store.attentionCount == 0 && store.workingCount == 0 {
                    Text("all quiet").font(.caption).foregroundStyle(Theme.dim)
                }
            }
            HStack(spacing: 6) {
                TabButton(title: "Sessions", icon: "bubble.left.and.bubble.right", page: .sessions, store: store)
                TabButton(title: "This Mac", icon: "laptopcomputer", page: .machine(""), store: store)
                ForEach(store.remoteHosts, id: \.self) { host in
                    TabButton(title: host, icon: "macstudio", page: .machine(host), store: store)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
    }

    // MARK: Sessions page

    @ViewBuilder private var sessionsPage: some View {
        let (groups, hidden) = store.groups(showOlder: showOlder, now: now)
        if scrolls {
            let items = groups.flatMap(\.sessions)
            let previews = items.filter { $0.state.needsAttention && $0.session.preview != nil }.count
            let rows: Int = items.count * 46 + previews * 30
            let height: Int = rows + groups.count * 30 + 74
            ScrollView { list(groups, hidden: hidden) }
                .frame(height: CGFloat(min(520, height)))
        } else {
            list(groups, hidden: hidden)
        }
    }

    private func list(_ groups: [SessionGroup], hidden: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            UsageLine(usage: store.usage)
            if groups.isEmpty {
                Text("No open sessions")
                    .font(.callout).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            ForEach(groups) { group in
                HStack(spacing: 6) {
                    Text(group.name.uppercased())
                        .font(Theme.label()).kerning(1).foregroundStyle(Theme.quiet)
                        .lineLimit(1).truncationMode(.middle)
                    if let host = group.host {
                        Label(host, systemImage: "network")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.quiet)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Theme.quiet.opacity(0.5), lineWidth: 1))
                    }
                }
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)

                ForEach(group.sessions, id: \.session.id) { item in
                    SessionRow(session: item.session, state: item.state, now: now,
                               stale: store.isStale(item.session, now: now),
                               animate: store.panelVisible,
                               onEnd: store.canEnd(item.session) ? { store.end([item.session]) } : nil) {
                        store.open(item.session)
                    }
                }
            }
            olderBar(hidden: hidden)
        }
        .padding(.bottom, 4)
    }

    /// Stale sessions stay folded away; this bar says what they cost and offers to clear them.
    @ViewBuilder private func olderBar(hidden: Int) -> some View {
        let stale = store.sessions.filter { store.isStale($0, now: now) }
        if !stale.isEmpty {
            let memory = stale.compactMap(\.memoryMB).reduce(0, +)
            let endable = stale.filter(store.canEnd)
            HStack(spacing: 10) {
                Button { showOlder.toggle(); confirmEndAll = false } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showOlder ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                        Text("\(stale.count) older idle" + (memory > 0 ? " · \(memoryText(memory))" : ""))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if showOlder && !endable.isEmpty {
                    Button(confirmEndAll ? "Really end \(endable.count)?" : "End all") {
                        if confirmEndAll { store.end(endable) }
                        confirmEndAll.toggle()
                    }
                    .buttonStyle(.plain).foregroundStyle(confirmEndAll ? Theme.accent : Theme.dim)
                    .help("Ends the Claude processes. The chats stay in history and can be resumed.")
                }
            }
            .font(.caption).foregroundStyle(Theme.dim)
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(store.hostErrors.keys.sorted(), id: \.self) { host in
                Label("\(host): \(store.hostErrors[host] ?? "unreachable")", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(Theme.accent).lineLimit(2)
            }
            if showSettings { SettingsView() }
            HStack(spacing: 14) {
                FooterButton(title: "Mark all seen") { store.markAllSeen() }
                    .disabled(!store.sessions.contains { store.displayState($0) == .needsLook })
                Spacer()
                Button { showSettings.toggle() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.plain).foregroundStyle(showSettings ? Theme.accent : Theme.dim)
                    .help("Settings")
                FooterButton(title: "Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

struct TabButton: View {
    let title: String
    let icon: String
    let page: Page
    @ObservedObject var store: Store

    var body: some View {
        let selected = store.page == page
        Button { store.page = page } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .foregroundStyle(selected ? Theme.accent : Theme.dim)
                .background(selected ? Theme.accent.opacity(0.12) : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Theme.accent.opacity(0.8) : Theme.faint, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct FooterButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain).font(.caption.weight(.medium))
            .foregroundStyle(enabled ? Theme.text : Theme.dim.opacity(0.5))
    }
}

struct SettingsView: View {
    @AppStorage("remoteHosts") private var remoteHosts = "studio"
    @AppStorage("notifications") private var notifications = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SSH hosts").font(.caption).foregroundStyle(Theme.dim)
                TextField("e.g. studio, server2", text: $remoteHosts)
                    .textFieldStyle(.roundedBorder).controlSize(.small)
            }
            HStack(spacing: 16) {
                Toggle("Notifications", isOn: $notifications)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            .font(.caption).controlSize(.small).tint(Theme.accent)
        }
    }
}

// MARK: Sessions

/// Token totals across every Claude Code session on this Mac, on one line.
struct UsageLine: View {
    let usage: UsageSummary

    var body: some View {
        HStack(spacing: 0) {
            Text("TOKENS").font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
            Spacer()
            part("5h", usage.fiveHours)
            part("today", usage.today)
            part("7d", usage.week)
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private func part(_ label: String, _ t: TokenTotals) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Theme.dim)
            Text(shortTokens(t.billed)).foregroundStyle(Theme.warn).fontWeight(.semibold)
        }
        .font(.system(size: 10, design: .monospaced))
        .padding(.leading, 14)
        .help("Claude Code on this Mac, \(label): \(t.fresh.formatted()) input + \(t.output.formatted()) output tokens, "
              + "plus \(t.cacheRead.formatted()) re-read from cache")
    }
}

struct SessionRow: View {
    let session: Session
    let state: DisplayState
    let now: Date
    let stale: Bool
    let animate: Bool
    let onEnd: (() -> Void)?
    let action: () -> Void

    @State private var hovering = false
    @State private var confirmEnd = false

    var body: some View {
        let accent = Theme.color(for: state)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    StatusIcon(state: state, animate: animate).frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.title)
                            .font(.callout.weight(state.needsAttention ? .semibold : .regular))
                            .foregroundStyle(state == .idle ? Color.white.opacity(0.5) : Theme.text)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(accent)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    trailing.opacity(state == .idle && !hovering ? 0.55 : 1)
                }
                // The agent's last words only where a decision is waiting; elsewhere they are a hover away.
                if state.needsAttention, let preview = session.preview {
                    Text(preview)
                        .font(.caption).foregroundStyle(Theme.text.opacity(0.65))
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .padding(.leading, 26)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(hovering ? accent.opacity(0.1) : .clear)
            .overlay(alignment: .leading) {
                if state.needsAttention { Rectangle().fill(accent).frame(width: 2).glow(accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0; if !$0 { confirmEnd = false } }
        .help(tooltip)
    }

    @ViewBuilder private var trailing: some View {
        if hovering, let onEnd {
            Button(confirmEnd ? "End?" : "End") {
                if confirmEnd { onEnd() }
                confirmEnd.toggle()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(confirmEnd ? Theme.accent : Theme.dim)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(confirmEnd ? Theme.accent : Theme.faint, lineWidth: 1))
            .help("Ends this Claude process. The chat stays in history and can be resumed.")
        } else {
            VStack(alignment: .trailing, spacing: 3) {
                if let model = session.model {
                    Text(model)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 120, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
                }
                if let tokens = session.contextTokens {
                    ContextMeter(tokens: tokens, window: session.contextWindow)
                }
            }
        }
    }

    private var subtitle: String {
        let age = shortAge(session.updatedAt, now: now)
        var text = session.kind.label + " · "
        switch state {
        case .working: text += age == "now" ? "working" : "working for \(age)"
        case .needsInput: text += "waiting for your input"
        case .needsLook: text += age == "now" ? "finished just now" : "finished \(age) ago"
        case .running: text += "running for \(shortAge(session.startedAt, now: now))"
        case .idle: text += age == "now" ? "idle" : "idle \(age)"
        }
        // Memory matters when deciding what to close, so only stale rows carry it.
        if stale, let mb = session.memoryMB { text += " · \(memoryText(mb))" }
        return text
    }

    private var tooltip: String {
        var lines = [session.cwd]
        if let mb = session.memoryMB { lines.append("Memory: \(memoryText(mb))") }
        if let preview = session.preview { lines.append("\n" + preview) }
        return lines.joined(separator: "\n")
    }
}

/// How full the session's context window is. Without a known limit, just the size.
struct ContextMeter: View {
    let tokens: Int
    let window: Int?

    var body: some View {
        let fill = window.map { min(1, Double(tokens) / Double(max($0, 1))) }
        let color = fill.map { $0 > 0.85 ? Theme.accent : Theme.warn } ?? Theme.dim
        HStack(spacing: 5) {
            Text(fill.map { "\(shortTokens(tokens)) · \(Int(($0 * 100).rounded()))%" } ?? shortTokens(tokens))
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
            if let fill {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(color).frame(width: max(2, 36 * fill))
                }
                .frame(width: 36, height: 3)
            }
        }
    }
}

struct StatusIcon: View {
    let state: DisplayState
    var animate = false

    var body: some View {
        let color = Theme.color(for: state)
        switch state {
        case .working:
            // A repeatForever animation keeps running, and burning CPU, after the panel
            // closes; a paused timeline does not.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
                let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                Circle().trim(from: 0.1, to: 0.85)
                    .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(2)
                    .rotationEffect(.degrees(animate ? turn * 360 : 0))
            }
        case .needsInput:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color).glow(color)
        case .needsLook:
            Circle().fill(color).padding(3).glow(color, radius: 5)
        case .running:
            Circle().fill(color).padding(4).glow(color)
        case .idle:
            Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1.5).padding(3)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.5), lineWidth: 1))
    }
}

// MARK: Machine monitor

struct MachinePage: View {
    @ObservedObject var store: Store
    let key: String

    var body: some View {
        let history = store.metrics[key] ?? []
        let latest = history.last
        VStack(spacing: 8) {
            if history.isEmpty {
                Text(store.hostErrors[key] == nil ? "Waiting for the first reading…" : "Machine unreachable")
                    .font(.callout).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                HStack(spacing: 8) {
                    MetricCard(title: "CPU", value: latest?.cpu.map { "\(Int($0.rounded()))%" },
                               color: Theme.accent, range: 0...100, points: history.map { ($0.date, $0.cpu) })
                    MetricCard(title: "GPU", value: latest?.gpu.map { "\(Int($0.rounded()))%" },
                               color: Theme.accent, range: 0...100, points: history.map { ($0.date, $0.gpu) })
                }
                HStack(spacing: 8) {
                    MetricCard(title: "TEMP", value: latest?.temp.map { "\(Int($0.rounded()))°C" },
                               color: Theme.accent, range: 20...110, points: history.map { ($0.date, $0.temp) })
                    MetricCard(title: "MEMORY",
                               value: latest?.memUsed.map { String(format: "%.0f", $0) },
                               unit: latest?.memTotal.map { String(format: "/ %.0f GB", $0) },
                               color: Theme.accent, range: 0...(latest?.memTotal ?? 100),
                               points: history.map { ($0.date, $0.memUsed) })
                }
                ModelsCard(models: store.models[key] ?? [])
            }
        }
        .padding(12)
    }
}

struct MetricCard: View {
    let title: String
    let value: String?
    var unit: String?
    let color: Color
    let range: ClosedRange<Double>
    let points: [(Date, Double?)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                Spacer()
                Text(value ?? "–")
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.text)
                if let unit {
                    Text(unit).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)
                }
            }
            LineGraph(points: points, range: range, color: color).frame(height: 44)
        }
        .padding(10)
        .card()
    }
}

/// History over the store's time window, newest at the right edge.
struct LineGraph: View {
    let points: [(Date, Double?)]
    let range: ClosedRange<Double>
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let end = points.last?.0 ?? Date()
            let span = max(range.upperBound - range.lowerBound, 1)
            let xy: [CGPoint] = points.compactMap { date, value in
                guard let value else { return nil }
                let x = 1 - end.timeIntervalSince(date) / Store.historyWindow
                let y = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span
                return CGPoint(x: x * geo.size.width, y: (1 - y) * (geo.size.height - 2) + 1)
            }
            ZStack {
                Path { p in
                    for i in 0...2 {
                        let y = geo.size.height * CGFloat(i) / 2
                        p.move(to: CGPoint(x: 0, y: y))
                        p.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.06), lineWidth: 1)

                if xy.count > 1, let first = xy.first, let last = xy.last {
                    Path { p in
                        p.move(to: CGPoint(x: first.x, y: geo.size.height))
                        xy.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0)],
                                         startPoint: .top, endPoint: .bottom))
                    Path { p in
                        p.move(to: first)
                        xy.dropFirst().forEach { p.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .glow(color, radius: 3)
                }
                if let last = xy.last {
                    Circle().fill(color).frame(width: 5, height: 5).glow(color).position(last)
                }
            }
        }
    }
}

/// Model servers on this machine and what each is holding in memory.
struct ModelsCard: View {
    let models: [LocalModel]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("LOCAL MODELS").font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
            if models.isEmpty {
                Text("No model server running").font(.caption).foregroundStyle(Theme.dim)
            }
            ForEach(Array(models.enumerated()), id: \.offset) { _, m in
                // A server holding under a gigabyte has not loaded its weights yet.
                let loaded = m.name != nil && (m.memGB ?? 0) >= 1
                HStack(spacing: 8) {
                    Circle().fill(loaded ? Theme.accent : Color.white.opacity(0.25))
                        .frame(width: 6, height: 6)
                    Text(m.name ?? "nothing loaded")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(m.name == nil ? Theme.dim : Theme.text)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(m.server + (m.port.map { " :\($0)" } ?? ""))
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
                    if m.name != nil, let gb = m.memGB {
                        Text(loaded ? String(format: "%.1f GB", gb) : "standby")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(loaded ? Theme.text : Theme.dim)
                            .frame(minWidth: 52, alignment: .trailing)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .card()
    }
}

// MARK: Menu bar

struct MenuBarLabel: View {
    @ObservedObject var store: Store

    var body: some View {
        let attention = store.attentionCount
        let working = store.workingCount
        HStack(spacing: 3) {
            Image(systemName: attention > 0 ? "exclamationmark.bubble.fill"
                  : working > 0 ? "ellipsis.bubble" : "bubble")
            if attention > 0 { Text("\(attention)") }
        }
    }
}
