import ServiceManagement
import SwiftUI

// MARK: Theme

/// Red and yellow on smoked glass. Colour is reserved for what needs attention; everything else is grey.
enum Theme {
    static let backgroundTop = Color(red: 0.05, green: 0.05, blue: 0.055)
    static let backgroundBottom = Color(red: 0.085, green: 0.085, blue: 0.09)
    static let accent = Color(red: 0.95, green: 0.22, blue: 0.24)
    static let title = Color(red: 1.0, green: 0.42, blue: 0.43)
    /// The accent for small text: lighter, because glass over a bright window is grey, not black.
    static let accentText = Color(red: 1.0, green: 0.6, blue: 0.61)
    static let warn = Color(red: 1.0, green: 0.7, blue: 0.25)
    static let text = Color.white.opacity(0.92)
    static let quiet = Color.white.opacity(0.78)
    static let dim = Color.white.opacity(0.66)
    static let idle = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.13)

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
        background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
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
        .background(TopPinner())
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

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.faint).frame(height: 1)
            if scrolls {
                // One height for every page: a panel that never resizes cannot jump.
                ScrollView { page(store.page) }.frame(maxHeight: .infinity, alignment: .top)
            } else {
                page(store.page)
            }
            Rectangle().fill(Theme.faint).frame(height: 1)
            footer
        }
        .frame(width: 400, height: scrolls ? Self.panelHeight : nil)
        .background(GlassBackground(live: scrolls))
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
    }

    /// Tall enough for a machine page, but never taller than the screen below the menu bar.
    static let panelHeight: CGFloat = min(780, (NSScreen.main?.visibleFrame.height ?? 800) - 16)

    @ViewBuilder private func page(_ page: Page) -> some View {
        switch page {
        case .sessions: sessionsPage
        case .machine(let key): MachinePage(store: store, key: key)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppTitle()
                Spacer()
                if store.attentionCount > 0 {
                    Chip(text: "\(store.attentionCount) to look at", color: Theme.warn)
                }
                if store.workingCount > 0 {
                    Chip(text: "\(store.workingCount) working", color: Theme.accentText)
                }
                if store.attentionCount == 0 && store.workingCount == 0 {
                    Text("all quiet").font(.caption).foregroundStyle(Theme.dim)
                }
            }
            HStack(spacing: 8) {
                Segments {
                    tab("Sessions", "bubble.left.and.bubble.right", .sessions)
                    tab("This Mac", store.status[""]?.battery == nil ? "desktopcomputer" : "laptopcomputer", .machine(""))
                    ForEach(store.remoteHosts, id: \.self) { host in tab(host, "server.rack", .machine(host)) }
                }
                Button { DashboardWindowController.shared.show(store: store) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(5).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.dim)
                .help("Open the dashboard: everything side by side, and history")
            }
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
    }

    private func tab(_ title: String, _ icon: String, _ page: Page) -> some View {
        SegmentButton(title: title, icon: icon, selected: store.page == page, fills: true) { store.page = page }
    }

    // MARK: Sessions page

    @ViewBuilder private var sessionsPage: some View {
        list(store.groups(showOlder: showOlder, now: now).groups)
    }

    private func list(_ groups: [SessionGroup]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let limits = store.planLimits { PlanLimitsCard(limits: limits, now: now) }
            UsageLine(usage: store.usage)
            if groups.isEmpty {
                Text("No open sessions")
                    .font(.callout).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            ForEach(groups) { group in
                Rectangle().fill(Theme.faint).frame(height: 1).padding(.horizontal, 12).padding(.top, 8)
                HStack(spacing: 6) {
                    Text(group.name)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet)
                        .lineLimit(1).truncationMode(.middle)
                    if let host = group.host {
                        Label(host, systemImage: "network")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.quiet)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Theme.quiet.opacity(0.5), lineWidth: 1))
                    }
                    if let clash = group.clash { ClashNote(text: clash) }
                }
                .padding(.horizontal, 12).padding(.top, 9).padding(.bottom, 2)

                ForEach(group.sessions, id: \.session.id) { item in
                    SessionRow(session: item.session, state: item.state, now: now,
                               stale: store.isStale(item.session, now: now),
                               animate: store.panelVisible,
                               onEnd: store.canEnd(item.session) ? { store.end([item.session]) } : nil) {
                        store.open(item.session)
                    }
                }
            }
            OlderBar(store: store, now: now, showOlder: $showOlder)
        }
        .padding(.bottom, 4)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(store.hostErrors.keys.sorted(), id: \.self) { host in
                Label("\(host): \(store.hostErrors[host] ?? "unreachable")", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(Theme.accentText).lineLimit(2)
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

/// Stale sessions stay folded away; this bar says what they cost and offers to clear them.
struct OlderBar: View {
    @ObservedObject var store: Store
    let now: Date
    @Binding var showOlder: Bool
    @State private var confirmEndAll = false

    var body: some View {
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
    @AppStorage("remoteHosts") private var remoteHosts = ""
    @AppStorage("notifications") private var notifications = true
    @AppStorage("pricePerKWh") private var price = 0.30
    @AppStorage(HotKey.Target.panel.setting) private var shortcut = HotKey.Target.panel.choices[0]
    @AppStorage(HotKey.Target.dashboard.setting) private var dashboardShortcut = HotKey.Target.dashboard.choices[0]
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    private func shortcutPicker(_ title: String, _ target: HotKey.Target, _ choice: Binding<String>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(Theme.dim)
            Picker("", selection: choice) {
                ForEach(target.choices, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            .onChange(of: choice.wrappedValue) { _, _ in HotKey.shared.apply() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SSH hosts").font(.caption).foregroundStyle(Theme.dim)
                TextField("e.g. server, mac-mini", text: $remoteHosts)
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
            HStack {
                Text("Electricity price").font(.caption).foregroundStyle(Theme.dim)
                TextField("0.30", value: $price, format: .number.precision(.fractionLength(2)))
                    .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 60)
                Text("€ per kWh").font(.caption).foregroundStyle(Theme.dim)
            }
            shortcutPicker("Open panel with", .panel, $shortcut)
            shortcutPicker("Open dashboard with", .dashboard, $dashboardShortcut)
        }
    }
}

// MARK: Sessions

/// Token totals across every Claude Code session on this Mac, on one line.
struct PlanLimitsCard: View {
    let limits: PlanLimits
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("CLAUDE PLAN").font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
                Spacer()
                Text("as of \(age)").font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.quiet)
                    .help("Claude Code's last reading of your plan usage (the same figures as Account & usage). "
                          + "It refreshes while Claude Code is in use.")
            }
            ForEach(limits.items) { row($0) }
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
    }

    private func row(_ l: PlanLimit) -> some View {
        let color = l.percent >= 90 ? Theme.accent : (l.percent >= 75 ? Theme.accent.opacity(0.75) : Theme.warn)
        return HStack(spacing: 8) {
            Text(l.label).font(.system(size: 10)).foregroundStyle(Theme.dim)
                .frame(width: 104, alignment: .leading).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.16))
                    Capsule().fill(color).frame(width: max(2, g.size.width * l.percent / 100))
                }
            }
            .frame(height: 4)
            Text("\(Int(l.percent.rounded()))%").font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(color).frame(width: 34, alignment: .trailing)
            Text(reset(l.resetsAt)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.quiet)
                .frame(width: 70, alignment: .trailing).lineLimit(1)
        }
        .help(l.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    private var age: String {
        let s = max(0, now.timeIntervalSince(limits.fetched))
        if s < 90 { return "just now" }
        if s < 5400 { return "\(Int(s / 60)) min ago" }
        if s < 2 * 86400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86400)) d ago"
    }

    private func reset(_ d: Date?) -> String {
        guard let d else { return "" }
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "reset" }
        if s < 3600 { return "in \(Int(s / 60)) min" }
        if s < 86400 { return "in \(Int(s / 3600)) h \(Int(s.truncatingRemainder(dividingBy: 3600) / 60)) m" }
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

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

/// Says that several agents are working in one repo at the same time.
struct ClashNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.warn).lineLimit(1)
            .help("They share one folder and can overwrite each other's changes. A git worktree per agent keeps them apart.")
    }
}

struct SessionRow: View {
    let session: Session
    let state: DisplayState
    let now: Date
    let stale: Bool
    let animate: Bool
    let onEnd: (() -> Void)?
    var clash: String? = nil      // a warning about other agents in the same repo
    var place: String? = nil      // the project, where rows are not grouped by it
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
                            .foregroundStyle(state == .idle ? Color.white.opacity(0.7) : Theme.text)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(state == .working ? Theme.accentText : accent)
                            .lineLimit(1)
                        if let clash { ClashNote(text: clash).padding(.top, 1) }
                    }
                    Spacer(minLength: 4)
                    trailing.opacity(state == .idle && !hovering ? 0.8 : 1)
                }
                // The agent's last words only where a decision is waiting; elsewhere they are a hover away.
                if state.needsAttention, let preview = session.preview {
                    Text(preview)
                        .font(.caption).foregroundStyle(Theme.text.opacity(0.8))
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
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(state == .idle ? Theme.quiet : Theme.accentText)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 120, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let tokens = session.contextTokens {
                    ContextMeter(tokens: tokens, window: session.contextWindow)
                }
            }
        }
    }

    private var subtitle: String {
        let age = shortAge(session.updatedAt, now: now)
        var text = (place.map { $0 + " · " } ?? "") + session.kind.label + " · "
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
                    Capsule().fill(Color.white.opacity(0.16))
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
            Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5).padding(3)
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

    // Bounded (three graphs, ten processes), so it needs no scrolling.
    var body: some View {
        let history = store.metrics[key] ?? []
        let latest = history.last
        let status = store.status[key]
        VStack(spacing: 8) {
            if history.isEmpty {
                Text(store.hostErrors[key] == nil ? "Waiting for the first reading…" : "Machine unreachable")
                    .font(.callout).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                HStack(spacing: 8) {
                    MetricCard(title: "CPU", value: latest?.cpu.map { "\(Int($0.rounded()))%" },
                               color: Theme.accent, range: 0...100, points: history.map { ($0.date, $0.cpu) },
                               graphHeight: 30)
                    MetricCard(title: "GPU", value: latest?.gpu.map { "\(Int($0.rounded()))%" },
                               color: Theme.accent, range: 0...100, points: history.map { ($0.date, $0.gpu) },
                               graphHeight: 30)
                    MetricCard(title: "TEMP", value: latest?.temp.map { "\(Int($0.rounded()))°" },
                               color: Theme.accent, range: 20...110, points: history.map { ($0.date, $0.temp) },
                               graphHeight: 30)
                }
                PowerCard(history: history)
                if let memory = status?.memory {
                    MemoryCard(memory: memory, pressure: status?.pressure,
                               swapUsed: status?.swapUsed, swapTotal: status?.swapTotal)
                }
                ProcessesCard(groups: store.processes[key])
                HStack(alignment: .top, spacing: 8) {
                    if let disk = status?.disk { StorageCard(disk: disk) }
                    SystemCard(battery: status?.battery, uptime: status?.uptime)
                }
                .fixedSize(horizontal: false, vertical: true)   // as tall as the storage card, not the column
                ModelsCard(models: store.models[key] ?? [])
            }
        }
        .padding(12)
    }
}

/// Power draw in watts with its history; the graph scales to the highest recent figure.
struct PowerCard: View {
    let history: [MetricSample]

    var body: some View {
        let latest = history.last { $0.power != nil }?.power
        let points = history.map { ($0.date, $0.power?.headline) }
        let peak = points.compactMap(\.1).max() ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(latest?.isChipOnly == true ? "POWER · CHIP" : "POWER")
                    .font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                Spacer()
                if let latest {
                    split(latest)
                    Text(watts(latest.headline))
                        .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.text)
                    Text("W").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)
                } else {
                    Text("needs admin, see README").font(.system(size: 10)).foregroundStyle(Theme.dim)
                }
            }
            if latest != nil {
                LineGraph(points: points, range: 0...max(10, peak * 1.2), color: Theme.warn).frame(height: 24)
            }
        }
        .padding(10)
        .card()
    }

    private func split(_ p: PowerSample) -> some View {
        let parts = [("CPU", p.cpu), ("GPU", p.gpu), ("RAM", p.dram)].compactMap { name, w in
            w.map { "\(name) \(watts($0))" }
        }
        return Text(parts.joined(separator: " · "))
            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)
            .padding(.trailing, 6)
    }

    private func watts(_ w: Double?) -> String {
        guard let w else { return "–" }
        return w < 10 ? String(format: "%.1f", w) : "\(Int(w.rounded()))"
    }
}

extension Level {
    var color: Color {
        switch self {
        case .ok: return Theme.quiet
        case .warn: return Theme.warn
        case .critical: return Theme.accent
        }
    }
}

/// A thin horizontal bar: `fraction` of the width filled.
struct Bar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(color)
                    .frame(width: max(fraction > 0 ? 2 : 0, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

struct MemoryCard: View {
    let memory: MemoryBreakdown
    let pressure: String?
    let swapUsed: Double?
    let swapTotal: Double?
    var narrow = false            // less room than the panel: a shorter legend

    private var parts: [(String, Double, Color)] {
        [("App", memory.app, Theme.accent),
         ("Wired", memory.wired, Theme.accent.opacity(0.5)),
         (narrow ? "Compr." : "Compressed", memory.compressed, Theme.warn),
         ("Cached", memory.cached, Color.white.opacity(0.28)),
         ("Free", memory.free, Color.white.opacity(0.08))]
    }

    var body: some View {
        let level = Level.pressure(pressure)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("MEMORY").font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                if let pressure {
                    HStack(spacing: 4) {
                        Circle().fill(level.color).frame(width: 6, height: 6)
                        Text("pressure \(pressure)").font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(level == .ok ? Theme.dim : level.color)
                    }
                    .help("macOS memory pressure: how hard the system is working to find free memory")
                }
                Spacer()
                Text(String(format: "%.0f", memory.used))
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                Text(String(format: "/ %.0f GB", memory.total))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)
            }
            // One bar, split into what holds the memory.
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { part in
                        Rectangle().fill(part.2)
                            .frame(width: max(0, (geo.size.width - 4) * part.1 / max(memory.total, 1)))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            HStack(spacing: 9) {
                ForEach(parts, id: \.0) { part in
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 1).fill(part.2 == Color.white.opacity(0.08) ? Color.white.opacity(0.2) : part.2)
                            .frame(width: 7, height: 7)
                        Text("\(part.0) \(String(format: "%.1f", part.1))")
                    }
                }
            }
            .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
            .lineLimit(1).minimumScaleFactor(0.8)
            if let used = swapUsed, let total = swapTotal {
                HStack(spacing: 8) {
                    Text("SWAP").font(Theme.label(9)).kerning(1).foregroundStyle(Theme.dim)
                    Bar(fraction: total > 0 ? used / total : 0, color: used >= 1 ? Theme.warn : Theme.quiet, height: 4)
                    Text(total > 0 ? String(format: "%.1f of %.0f GB", used, total) : "none")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
                        .fixedSize()
                }
                .help("Memory pushed out to disk. Gigabytes here mean the machine is short of RAM.")
            }
        }
        .padding(10)
        .card()
    }
}

/// The apps holding the most memory, as bars scaled to the largest. Agents and model servers in red.
struct ProcessesCard: View {
    let groups: [ProcessGroup]?
    var limit: Int? = nil         // show this many until asked for all
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("TOP MEMORY").font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                Spacer()
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.accent).frame(width: 7, height: 7)
                    Text("AI agents & models")
                }
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
            }
            if let groups, !groups.isEmpty {
                let largest = groups.map(\.memGB).max() ?? 1
                ForEach(showAll ? groups : Array(groups.prefix(limit ?? groups.count)), id: \.name) { g in
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Text(g.name).foregroundStyle(g.ai ? Theme.text : Theme.quiet)
                                .lineLimit(1).truncationMode(.middle)
                            if g.count > 1 {
                                Text("×\(g.count)").foregroundStyle(Theme.dim).fixedSize()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Bar(fraction: g.memGB / max(largest, 0.001),
                            color: g.ai ? Theme.accent : Color.white.opacity(0.35))
                            .frame(width: limit == nil ? 120 : 84)
                        Text(g.memGB >= 1 ? String(format: "%.1f GB", g.memGB)
                                          : String(format: "%.0f MB", g.memGB * 1024))
                            .foregroundStyle(g.ai ? Theme.text : Theme.dim)
                            .frame(width: 52, alignment: .trailing)
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .help(g.count > 1 ? "\(g.count) processes" : "1 process")
                }
                if let limit, groups.count > limit {
                    MoreButton(expanded: $showAll, more: "\(groups.count - limit) more")
                }
            } else {
                Text(groups == nil ? "Reading processes…" : "No processes")
                    .font(.caption).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            }
        }
        .padding(10)
        .card()
    }
}

struct StorageCard: View {
    let disk: DiskSpace

    var body: some View {
        let level = Level.storage(free: disk.free, total: disk.total)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("STORAGE").font(Theme.label()).kerning(1).foregroundStyle(Theme.dim)
                Spacer()
                Text(String(format: "%.0f", disk.free))
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(level == .ok ? Theme.text : level.color)
                Text("GB free").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.dim)
            }
            Bar(fraction: disk.total > 0 ? 1 - disk.free / disk.total : 0,
                color: level == .ok ? Color.white.opacity(0.45) : level.color, height: 8)
            Text(String(format: "%.0f of %.0f GB used", disk.total - disk.free, disk.total))
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.dim)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .card()
    }
}

/// Battery (laptops only) and uptime.
struct SystemCard: View {
    let battery: BatteryState?
    let uptime: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let battery {
                let level = Level.battery(battery)
                HStack(spacing: 6) {
                    Image(systemName: battery.onBattery ? Self.symbol(battery.percent) : "battery.100percent.bolt")
                        .foregroundStyle(level == .ok ? Theme.quiet : level.color)
                    Text("\(battery.percent)%")
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(level == .ok ? Theme.text : level.color)
                }
                .help(battery.onBattery ? "On battery" : "On power")
            }
            if let uptime {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.dim)
                    Text("up \(uptimeText(uptime))")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.quiet)
                }
                .help("Time since the last restart")
            }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(width: 104, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    static func symbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

struct MetricCard: View {
    let title: String
    let value: String?
    var unit: String?
    let color: Color
    let range: ClosedRange<Double>
    let points: [(Date, Double?)]
    var graphHeight: CGFloat = 44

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
            LineGraph(points: points, range: range, color: color).frame(height: graphHeight)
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
        HStack(spacing: 3) {
            Image(nsImage: Brand.menuImage(working: store.workingCount > 0, attention: attention > 0))
            if attention > 0 { Text("\(attention)") }
        }
    }
}
