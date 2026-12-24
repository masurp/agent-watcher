import AppKit
import Foundation

final class Store: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var hostErrors: [String: String] = [:]
    @Published private(set) var seen: [String: Double]
    @Published private(set) var metrics: [String: [MetricSample]] = [:]   // "" = this Mac
    @Published var page: Page = .sessions
    @Published private(set) var usage = UsageSummary()
    @Published private(set) var planLimits: PlanLimits?
    @Published private(set) var models: [String: [LocalModel]] = [:]       // "" = this Mac
    @Published private(set) var status: [String: MachineStatus] = [:]
    @Published private(set) var processes: [String: [ProcessGroup]] = [:]
    /// Set while the panel is open, so the visible machine page can refresh faster.
    @Published var panelVisible = false
    /// Set while the dashboard window shows the live pages of every machine.
    @Published var dashboardLive = false
    /// Goes up whenever the stored history has new data to show.
    @Published private(set) var historyVersion = 0

    let history = HistoryStore()
    let usageHistory = UsageHistory()
    private let historyQueue = DispatchQueue(label: "aiwatcher.history", qos: .utility)
    private var averagers: [String: MinuteAverager] = [:]
    /// Only the running app writes history; --dump and --snapshot leave the files alone.
    private var recordsHistory = false

    private let defaults = UserDefaults.standard
    private let scanner = ClaudeLocalScanner()
    private let scanQueue = DispatchQueue(label: "aiwatcher.scan")
    private let usageScanner = UsageScanner()
    private let usageQueue = DispatchQueue(label: "aiwatcher.usage", qos: .utility)
    private let probeQueue = DispatchQueue(label: "aiwatcher.probe", attributes: .concurrent)

    private var localClaude: [Session] = []
    private var probed: [String: [Session]] = [:]   // "" = this Mac, otherwise ssh host
    private var inFlight = Set<String>()
    private var lastTicks: [String: [UInt32]] = [:]
    private var lastEnergy: [String: (date: Date, joules: [String: Double])] = [:]
    private var lastProcessRead: [String: Date] = [:]
    /// The process list is read only for the machine page on screen, and at most this often.
    static let processInterval: TimeInterval = 6
    private let notifier = Notifier()
    private var lastStates: [String: RawState] = [:]
    /// Transitions wait a few seconds before notifying, so a brief flicker stays silent.
    private var pendingNotices: [String: (state: RawState, since: Date)] = [:]
    private var timer: Timer?
    private var tickCount = 0

    /// Sessions that finished before the app was first launched are not "new".
    private let baseline: Double

    init() {
        defaults.register(defaults: ["notifications": true, "pricePerKWh": 0.30])
        seen = defaults.dictionary(forKey: "seen") as? [String: Double] ?? [:]
        if defaults.object(forKey: "baseline") == nil {
            defaults.set(Date().timeIntervalSince1970, forKey: "baseline")
        }
        baseline = defaults.double(forKey: "baseline")
    }

    private(set) var isDemo = false

    var remoteHosts: [String] {
        if isDemo { return [Demo.host] }
        return (defaults.string(forKey: "remoteHosts") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
    }

    // MARK: Polling

    func start() {
        recordsHistory = true
        notifier.onOpen = { [weak self] id in
            if id.hasPrefix(Self.planNotice) { return StatusPanel.toggle() }
            guard let self, let s = self.sessions.first(where: { $0.id == id }) else { return }
            self.open(s)
        }
        notifier.setUp()
        HotKey.shared.onDashboard = { [weak self] in
            if let self { DashboardWindowController.shared.toggle(store: self) }
        }
        DispatchQueue.main.async { HotKey.shared.apply() }      // once the app is running
        tick()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        scanQueue.async { [scanner] in
            let found = scanner.scan()
            DispatchQueue.main.async {
                self.localClaude = found
                self.publish()
            }
        }
        // Local Claude is a cheap file read; process probes and ssh run less often.
        if tickCount % 3 == 0 { probe(host: nil) }
        if tickCount % 30 == 0 {
            usageQueue.async { [usageScanner] in
                let summary = usageScanner.scan()
                DispatchQueue.main.async { if summary != self.usage { self.usage = summary } }
            }
        }
        if tickCount % 10 == 1 {
            usageQueue.async {
                let limits = PlanLimitsReader.read()
                DispatchQueue.main.async {
                    if limits != self.planLimits { self.planLimits = limits }
                    self.notifyLimits()
                }
            }
        }
        let hosts = remoteHosts
        if tickCount % 5 == 0 {
            for stale in probed.keys where !stale.isEmpty && !hosts.contains(stale) {
                probed[stale] = nil
                hostErrors[stale] = nil
                metrics[stale] = nil
                models[stale] = nil
                status[stale] = nil
                processes[stale] = nil
            }
            hosts.forEach { probe(host: $0) }
        }
        // Keep a sparse history in the background; sample every tick for the page on screen.
        for key in [""] + hosts
        where tickCount % 5 == 0 || dashboardLive || (panelVisible && page == .machine(key)) {
            sample(key)
        }
        // History from the hosts' own recorders every five minutes, token use every half hour.
        if tickCount % 150 == 5 { syncHistory(usage: tickCount % 900 == 5) }
        tickCount += 1
    }

    /// Brings the stored history up to date in the background, then announces it.
    func syncHistory(usage: Bool) {
        let hosts = remoteHosts
        historyQueue.async { [history, usageHistory] in
            hosts.forEach { history.fetch(host: $0) }
            if usage {
                usageHistory.refresh(host: nil)
                hosts.forEach { usageHistory.refresh(host: $0) }
            }
            DispatchQueue.main.async { self.historyVersion += 1 }
        }
    }

    var electricityPrice: Double { defaults.double(forKey: "pricePerKWh") }

    static let historyWindow: TimeInterval = 15 * 60

    private func sample(_ key: String) {
        let flight = "metrics:" + key
        guard !inFlight.contains(flight) else { return }
        inFlight.insert(flight)
        let now = Date()
        let withProcesses = (dashboardLive || (panelVisible && page == .machine(key)))
            && now.timeIntervalSince(lastProcessRead[key] ?? .distantPast) >= Self.processInterval
        if withProcesses { lastProcessRead[key] = now }
        probeQueue.async {
            let reading = Metrics.read(host: key.isEmpty ? nil : key, processes: withProcesses)
            DispatchQueue.main.async {
                self.inFlight.remove(flight)
                guard let reading else { return }
                self.record(reading, key: key)
            }
        }
    }

    private func record(_ r: Metrics.Reading, key: String) {
        var cpu: Double?
        if let new = r.ticks {
            if let old = lastTicks[key] { cpu = Metrics.cpuPercent(from: old, to: new) }
            lastTicks[key] = new
        }
        let now = Date()
        var power: PowerSample?
        if let reading = r.power {
            let previous = lastEnergy[key]
            power = PowerSample.from(reading, previous: previous?.joules,
                                     seconds: previous.map { now.timeIntervalSince($0.date) } ?? 0)
            if let joules = reading.energy { lastEnergy[key] = (now, joules) }
        }
        let sample = MetricSample(date: now, cpu: cpu, gpu: r.gpu, temp: r.temp,
                                  memUsed: r.memUsed, memTotal: r.memTotal, power: power)
        if recordsHistory {
            var loads: [AgentKind: AgentLoad] = [:]
            for (name, pair) in r.agents ?? [:] where pair.count == 2 {
                if let agent = AgentKind(rawValue: name) { loads[agent] = AgentLoad(count: Int(pair[0]), cpu: pair[1]) }
            }
            if let row = averagers[key, default: MinuteAverager()].add(sample, agents: loads) {
                historyQueue.async { [history = self.history] in history.append(row, key: key) }
            }
        }
        var history = metrics[key] ?? []
        history.append(sample)
        history.removeAll { now.timeIntervalSince($0.date) > Self.historyWindow }
        metrics[key] = history
        if let found = r.models, found != models[key] { models[key] = found }
        if r.status != status[key] { status[key] = r.status }
        if let found = r.processes, found != processes[key] { processes[key] = found }
    }

    private func probe(host: String?) {
        let key = host ?? ""
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        probeQueue.async {
            let result = Probe.run(host: host, kinds: host == nil ? ["pi", "hermes"] : ["claude", "pi", "hermes"])
            DispatchQueue.main.async {
                self.inFlight.remove(key)
                self.apply(result, key: key)
                self.publish()
            }
        }
    }

    private func apply(_ result: Result<[Session], Probe.Failure>, key: String) {
        switch result {
        case .success(let found):
            probed[key] = found
            if !key.isEmpty { hostErrors[key] = nil }
        case .failure(let failure):
            probed[key] = []
            if !key.isEmpty { hostErrors[key] = failure.message }
        }
    }

    private func publish() {
        let all = localClaude + probed.keys.sorted().flatMap { probed[$0] ?? [] }
        if all != sessions { sessions = all }
        notifyTransitions()
    }

    private func notifyTransitions() {
        let now = Date()
        for s in sessions {
            if let old = lastStates[s.id], old != s.state {
                // "Finished" needs fresh evidence of a completed turn, not just activity
                // stopping (pi looks busy while you merely type in it).
                let justFinished = old == .busy && s.state == .idle && now.timeIntervalSince(s.updatedAt) < 30
                if s.state == .waiting || justFinished {
                    pendingNotices[s.id] = (s.state, now)
                } else {
                    pendingNotices[s.id] = nil
                }
            }
            lastStates[s.id] = s.state
        }
        let live = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        lastStates = lastStates.filter { live[$0.key] != nil }
        for (id, notice) in pendingNotices {
            guard let s = live[id], s.state == notice.state else { pendingNotices[id] = nil; continue }
            guard now.timeIntervalSince(notice.since) >= 3 else { continue }
            pendingNotices[id] = nil
            guard defaults.bool(forKey: "notifications") else { continue }
            notifier.post(
                sessionId: id,
                title: s.state == .waiting ? "Needs your input" : "Finished",
                subtitle: "\((s.project as NSString).lastPathComponent) · \(s.title)",
                body: s.preview ?? "", needsInput: s.state == .waiting)
        }
    }

    private static let planNotice = "plan|"

    private func notifyLimits() {
        guard defaults.bool(forKey: "notifications"), let limits = planLimits else { return }
        let stored = defaults.data(forKey: "planAlerts").flatMap { try? JSONDecoder().decode([String: PlanAlerts.Mark].self, from: $0) }
        var marks = stored ?? [:]
        for (limit, level) in PlanAlerts.due(limits.items, marks: &marks) {
            notifier.post(sessionId: Self.planNotice + limit.label, title: "Claude limit over \(level)%", subtitle: limit.label,
                          body: PlanAlerts.text(limit), needsInput: false)
        }
        if marks != stored { defaults.set(try? JSONEncoder().encode(marks), forKey: "planAlerts") }
    }

    // MARK: Ending sessions

    /// Only idle Claude sessions on this Mac; the chat stays in history and can be resumed.
    func canEnd(_ s: Session) -> Bool {
        s.host == nil && s.kind == .claude && s.pid != nil && s.state == .idle
    }

    func end(_ targets: [Session]) {
        for s in targets where canEnd(s) {
            // The pid may have been reused since the scan; check it is still Claude.
            if let pid = s.pid, scanner.isLiveClaude(pid: pid) { kill(Int32(pid), SIGTERM) }
        }
    }

    func isStale(_ s: Session, now: Date) -> Bool {
        displayState(s) == .idle && now.timeIntervalSince(s.updatedAt) > Self.staleAfter
    }

    /// One synchronous pass, for --dump and --snapshot.
    func loadOnce() {
        localClaude = scanner.scan()
        apply(Probe.run(host: nil, kinds: ["pi", "hermes"]), key: "")
        for host in remoteHosts {
            apply(Probe.run(host: host, kinds: ["claude", "pi", "hermes"]), key: host)
        }
        usage = usageScanner.scan()
        planLimits = PlanLimitsReader.read()
        // Two readings a moment apart, so CPU has a delta to show.
        for key in [""] + remoteHosts {
            for pass in 0..<2 {
                if let r = Metrics.read(host: key.isEmpty ? nil : key, processes: pass == 1) { record(r, key: key) }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        publish()
    }

    /// Fills the store with invented data, for screenshots. Touches no files or settings.
    func showDemo(now: Date) {
        isDemo = true
        let demo = Demo.sessions(now: now)
        sessions = demo.map(\.session)
        seen = Dictionary(uniqueKeysWithValues: demo.filter(\.seen).map { ($0.session.id, now.timeIntervalSince1970) })
        usage = Demo.usage
        planLimits = Demo.limits(now: now)
        for key in ["", Demo.host] {
            let remote = !key.isEmpty
            metrics[key] = Demo.metrics(remote: remote, now: now)
            status[key] = Demo.status(remote: remote)
            processes[key] = Demo.processes(remote: remote)
            models[key] = Demo.models(remote: remote)
        }
    }

    // MARK: Seen state

    func displayState(_ s: Session) -> DisplayState {
        switch s.state {
        case .busy: return .working
        case .waiting: return .needsInput
        case .running: return .running
        case .idle:
            let finished = s.updatedAt.timeIntervalSince1970
            // A session that has not run a turn yet has nothing to look at.
            let ranATurn = s.updatedAt.timeIntervalSince(s.startedAt) > 3
            return ranATurn && finished > max(seen[s.id] ?? 0, baseline) ? .needsLook : .idle
        }
    }

    func markSeen(_ targets: [Session]) {
        let now = Date().timeIntervalSince1970
        var next = seen
        for s in targets { next[s.id] = now }
        // Forget sessions that no longer exist.
        let live = Set(sessions.map(\.id))
        next = next.filter { live.contains($0.key) }
        seen = next
        defaults.set(next, forKey: "seen")
    }

    func markAllSeen() {
        markSeen(sessions.filter { displayState($0) == .needsLook })
    }

    var attentionCount: Int { sessions.filter { displayState($0).needsAttention }.count }
    var workingCount: Int { sessions.filter { $0.state == .busy }.count }

    // MARK: Grouping

    /// Idle sessions untouched for this long are folded away unless asked for.
    static let staleAfter: TimeInterval = 12 * 3600

    func groups(showOlder: Bool, now: Date) -> (groups: [SessionGroup], hidden: Int) {
        var hidden = 0
        var buckets: [String: SessionGroup] = [:]
        for s in sessions {
            let state = displayState(s)
            if !showOlder, isStale(s, now: now) {
                hidden += 1
                continue
            }
            var g = buckets[s.groupId] ?? SessionGroup(
                id: s.groupId, name: (s.project as NSString).lastPathComponent, host: s.host, sessions: [])
            g.sessions.append((s, state))
            buckets[s.groupId] = g
        }
        func rank(_ g: SessionGroup) -> (Int, Date) {
            (g.sessions.map(\.state.rawValue).min() ?? 9, g.sessions.map(\.session.updatedAt).max() ?? .distantPast)
        }
        let sorted = buckets.values
            .map { g -> SessionGroup in
                var g = g
                g.sessions.sort {
                    ($0.state.rawValue, $1.session.updatedAt) < ($1.state.rawValue, $0.session.updatedAt)
                }
                return g
            }
            .sorted { a, b in
                let (ra, rb) = (rank(a), rank(b))
                return ra.0 != rb.0 ? ra.0 < rb.0 : ra.1 > rb.1
            }
        return (sorted, hidden)
    }

    // MARK: Opening

    func open(_ s: Session) {
        markSeen([s])
        guard !s.cwd.isEmpty else { return }
        if let host = s.host {
            let path = s.cwd.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.cwd
            if let url = URL(string: "vscode://vscode-remote/ssh-remote+\(host)\(path)") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let folder = URL(fileURLWithPath: s.cwd)
        if let vscode = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") {
            NSWorkspace.shared.open([folder], withApplicationAt: vscode, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(folder)
        }
    }
}
