import Foundation

/// The time span the history charts cover.
enum DashRange: String, CaseIterable, Identifiable {
    case day = "24 h", week = "7 d", month = "30 d", quarter = "90 d", year = "1 y", all = "All"
    var id: String { rawValue }

    var seconds: Double {
        switch self {
        case .day: return 86400
        case .week: return 7 * 86400
        case .month: return 30 * 86400
        case .quarter: return 90 * 86400
        case .year: return 365 * 86400
        case .all: return .infinity         // from the first record on; see DashboardSummary.make
        }
    }

    /// What one bar covers.
    var barUnit: Calendar.Component {
        switch self {
        case .day: return .hour
        case .week, .month, .quarter: return .day
        case .year, .all: return .weekOfYear
        }
    }

    var barName: String {
        switch barUnit {
        case .hour: return "hour"
        case .day: return "day"
        default: return "week"
        }
    }

    /// Seconds one point of a line chart averages over: about 300 points per chart.
    var lineBucket: Double {
        switch self {
        case .day: return 300
        case .week: return 1800
        case .month: return 7200
        case .quarter: return 6 * 3600
        case .year, .all: return 86400
        }
    }
}

/// How the token chart is divided.
enum TokenSplit: String, CaseIterable, Identifiable {
    case agent = "Agent", type = "Type", model = "Model"
    var id: String { rawValue }
}

/// One mark of a chart. `segment` separates stretches of a line that a gap in the data divides.
struct SeriesPoint: Identifiable, Equatable {
    var date: Date
    var series: String
    var value: Double
    var segment = 0
    var id: String { "\(series)#\(segment)#\(date.timeIntervalSince1970)" }
}

struct Ranked: Identifiable, Equatable {
    var name: String
    var value: Double
    var agent: AgentKind? = nil     // for models: whose model it is
    var replies = 0
    var id: String { name }
}

extension AgentKind {
    var title: String {
        switch self {
        case .claude: return "Claude"
        case .pi: return "pi"
        case .hermes: return "Hermes"
        }
    }
}

/// Everything the history pages show, worked out from the stored history for one choice of
/// time span and agents.
struct DashboardSummary: Equatable {
    var start = Date()
    var end = Date()

    var billed = 0              // input + cache writes + output
    var cacheRead = 0
    var replies = 0
    var sessions = 0
    var kWh = 0.0
    var cost = 0.0
    var runningHours: [AgentKind: Double] = [:]

    var tokens: [SeriesPoint] = []
    var tokenSeries: [String] = []
    var replyPoints: [SeriesPoint] = []
    var sessionPoints: [SeriesPoint] = []
    var runningPoints: [SeriesPoint] = []
    var models: [Ranked] = []
    var projects: [Ranked] = []

    var energyOverview = EnergyOverview()

    var machines: [String] = []             // display names, in order
    var machineStart = Date()               // where the machine charts begin: the span, or the first measurement
    var chipOnly: Set<String> = []          // machines whose watts cover the chip only
    var power: [SeriesPoint] = []
    var energy: [SeriesPoint] = []          // kWh per bar and machine
    var cpu: [SeriesPoint] = []
    var gpu: [SeriesPoint] = []
    var temp: [SeriesPoint] = []
    var mem: [SeriesPoint] = []

    static let typeSeries = ["Input", "Cache write", "Output", "Cache read"]
    static let otherModels = "Other"
    static let modelsPerAgent = 4

    /// The models the chart names: the largest, but a new model starts small and would hide under
    /// "Other" for weeks, so the newest one takes the last place if it is not among them.
    static func named(_ bySize: [String], newest: String?) -> [String] {
        let top = Array(bySize.prefix(modelsPerAgent))
        guard let newest, bySize.contains(newest), !top.contains(newest) else { return top }
        return top.dropLast() + [newest]
    }

    /// The agent's model whose first recorded use is the most recent.
    static func newestModel(of agent: AgentKind, in events: [UsageEvent]) -> String? {
        var first: [String: Date] = [:]
        for e in events where e.agent == agent && e.row.billed > 0 {
            first[e.row.model] = min(first[e.row.model] ?? .distantFuture, e.date)
        }
        return first.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }

    static func machineName(_ key: String) -> String { key.isEmpty ? "This Mac" : key }

    /// The start of the hour, day or week a date falls in.
    static func barStart(_ date: Date, unit: Calendar.Component, calendar: Calendar) -> Date {
        calendar.dateInterval(of: unit, for: date)?.start ?? date
    }

    /// `machine` limits token use to one machine's sessions; nil takes them all, also those of hosts no longer watched.
    static func make(events recorded: [UsageEvent], rows: [String: [HistoryRow]], keys: [String],
                     range: DashRange, now: Date, agents: Set<AgentKind>, split: TokenSplit,
                     price: Double, machine: String? = nil, calendar: Calendar = .current) -> DashboardSummary {
        let all = machine == nil ? recorded : recorded.filter { $0.host == machine }
        var s = DashboardSummary()
        s.end = now
        if range == .all {
            // From the first hour of token use or the first measurement, whichever is earlier.
            let firstUse = all.filter { agents.contains($0.agent) }.map(\.row.hour).min()
            let firstRow = keys.compactMap { rows[$0]?.first?.time }.min()
            let first = [firstUse, firstRow].compactMap { $0 }.min() ?? now.timeIntervalSince1970 - 86400
            s.start = Date(timeIntervalSince1970: min(first, now.timeIntervalSince1970 - 86400))
        } else {
            s.start = now.addingTimeInterval(-range.seconds)
        }
        let unit = range.barUnit
        func bar(_ date: Date) -> Date { barStart(date, unit: unit, calendar: calendar) }

        // Token use. An hour of use counts if the hour started inside the span.
        let events = all.filter { agents.contains($0.agent) && $0.date >= bar(s.start) && $0.date <= now }
        s.billed = events.reduce(0) { $0 + $1.row.billed }
        s.cacheRead = events.reduce(0) { $0 + $1.row.cacheRead }
        s.replies = events.reduce(0) { $0 + $1.row.messages }
        s.sessions = Set(events.map(\.session)).count

        var byModel: [String: Double] = [:], byProject: [String: Double] = [:]
        var modelAgent: [String: AgentKind] = [:], modelReplies: [String: Int] = [:], projectReplies: [String: Int] = [:]
        for e in events where e.row.model != "<synthetic>" {
            byModel[e.row.model, default: 0] += Double(e.row.billed)
            modelReplies[e.row.model, default: 0] += e.row.messages
            modelAgent[e.row.model] = e.agent
            byProject[e.project, default: 0] += Double(e.row.billed)
            projectReplies[e.project, default: 0] += e.row.messages
        }
        func ranked(_ totals: [String: Double], replies: [String: Int]) -> [Ranked] {
            totals.filter { $0.value > 0 || (replies[$0.key] ?? 0) > 0 }
                .map { Ranked(name: $0.key, value: $0.value, agent: modelAgent[$0.key], replies: replies[$0.key] ?? 0) }
                .sorted { ($0.value, $1.name) > ($1.value, $0.name) }
        }
        // Every model, so the local ones are not crowded out by Claude's far larger counts.
        s.models = Array(ranked(byModel, replies: modelReplies).prefix(40))
        s.projects = Array(ranked(byProject, replies: projectReplies).prefix(10)).map {
            var p = $0; p.agent = nil; return p
        }

        // The token chart, divided as asked. By model: four models of each agent, the
        // rest together, so pi's models show beside Claude's.
        var topModels: [String] = []
        for agent in HistoryRow.agentOrder where agents.contains(agent) {
            let used = ranked(byModel, replies: modelReplies).filter { $0.agent == agent && $0.value > 0 }.map(\.name)
            topModels += named(used, newest: newestModel(of: agent, in: all))
        }
        var tokenTotals: [Date: [String: Double]] = [:]
        for e in events {
            let slot = bar(e.date)
            switch split {
            case .agent:
                tokenTotals[slot, default: [:]][e.agent.title, default: 0] += Double(e.row.billed)
            case .model:
                let name = topModels.contains(e.row.model) ? e.row.model : otherModels
                tokenTotals[slot, default: [:]][name, default: 0] += Double(e.row.billed)
            case .type:
                let parts = [e.row.input, e.row.cacheWrite, e.row.output, e.row.cacheRead]
                for (name, n) in zip(typeSeries, parts) { tokenTotals[slot, default: [:]][name, default: 0] += Double(n) }
            }
        }
        switch split {
        case .agent: s.tokenSeries = [AgentKind.claude, .pi].map(\.title)
        case .model: s.tokenSeries = topModels + (byModel.filter { $0.value > 0 }.count > topModels.count ? [otherModels] : [])
        case .type: s.tokenSeries = typeSeries
        }
        s.tokens = points(tokenTotals, order: s.tokenSeries)

        var replyTotals: [Date: [String: Double]] = [:]
        var sessionSets: [Date: [String: Set<String>]] = [:]
        for e in events {
            replyTotals[bar(e.date), default: [:]][e.agent.title, default: 0] += Double(e.row.messages)
            sessionSets[bar(e.date), default: [:]][e.agent.title, default: []].insert(e.session)
        }
        let agentOrder = HistoryRow.agentOrder.map(\.title)
        s.replyPoints = points(replyTotals, order: agentOrder)
        s.sessionPoints = points(sessionSets.mapValues { $0.mapValues { Double($0.count) } }, order: agentOrder)

        // Machines.
        let from = s.start.timeIntervalSince1970
        var minutes: [AgentKind: Set<Int>] = [:]
        var energyTotals: [Date: [String: Double]] = [:]
        s.machines = keys.map(machineName)
        for key in keys {
            let name = machineName(key)
            let mine = (rows[key] ?? []).filter { $0.time >= from && $0.time <= now.timeIntervalSince1970 }
            if HistoryMath.mostlyChipOnly(mine) { s.chipOnly.insert(name) }
            s.kWh += HistoryMath.kWh(mine)
            for row in mine {
                if let watts = row.watts {
                    energyTotals[bar(Date(timeIntervalSince1970: row.time)), default: [:]][name, default: 0] += watts / 60 / 1000
                }
                for agent in row.agents.keys where agents.contains(agent) {
                    minutes[agent, default: []].insert(Int(row.time) / 60)
                }
            }
            let buckets = HistoryMath.buckets(mine, seconds: range.lineBucket)
            s.power += line(buckets, name, range.lineBucket, \.watts)
            s.cpu += line(buckets, name, range.lineBucket, \.cpu)
            s.gpu += line(buckets, name, range.lineBucket, \.gpu)
            s.temp += line(buckets, name, range.lineBucket, \.temp)
            s.mem += line(buckets, name, range.lineBucket, \.mem)
        }
        s.cost = s.kWh * price
        let firstMeasured = keys.compactMap { rows[$0]?.first { $0.time >= from }?.time }.min()
        s.machineStart = max(s.start, Date(timeIntervalSince1970: firstMeasured ?? from))
        s.energy = points(energyTotals, order: s.machines)
        s.runningHours = minutes.mapValues { Double($0.count) / 60 }
        var runningTotals: [Date: [String: Double]] = [:]
        for (agent, set) in minutes {
            for minute in set {
                runningTotals[bar(Date(timeIntervalSince1970: Double(minute * 60))), default: [:]][agent.title, default: 0] += 1.0 / 60
            }
        }
        s.runningPoints = points(runningTotals, order: agentOrder)
        s.energyOverview = EnergyOverview.make(rows: rows, keys: keys, now: now, price: price, calendar: calendar)
        return s
    }

    private static func points(_ totals: [Date: [String: Double]], order: [String]) -> [SeriesPoint] {
        totals.keys.sorted().flatMap { date in
            order.compactMap { name in
                guard let value = totals[date]?[name], value > 0 else { return nil }
                return SeriesPoint(date: date, series: name, value: value)
            }
        }
    }

    /// A line through the buckets that have a value; a pause of more than two buckets starts a new stretch.
    private static func line(_ buckets: [HistoryBucket], _ name: String, _ step: Double,
                             _ value: KeyPath<HistoryBucket, Double?>) -> [SeriesPoint] {
        var out: [SeriesPoint] = []
        var segment = 0
        var last: Date?
        for b in buckets {
            guard let v = b[keyPath: value] else { continue }
            if let last, b.start.timeIntervalSince(last) > step * 2.5 { segment += 1 }
            out.append(SeriesPoint(date: b.start, series: name, value: v, segment: segment))
            last = b.start
        }
        return out
    }
}

// MARK: Energy overview

/// Energy and cost over fixed spans, independent of the span chosen for the charts.
struct EnergyOverview: Equatable {
    struct Span: Equatable, Identifiable {
        var title: String
        var hours: Double                   // length of the span
        var kWh: [String: Double] = [:]     // per machine
        var measuredHours: [String: Double] = [:]
        var id: String { title }
        var total: Double { kWh.values.reduce(0, +) }
    }

    var price = 0.0
    var machines: [String] = []
    var chipOnly: Set<String> = []
    var spans: [Span] = []
    var weeks: [SeriesPoint] = []           // kWh per week and machine, the last 12 weeks
    var averageWatts: [String: Double] = [:]    // while measured, last 30 days
    var perYear: [String: Double] = [:]     // kWh a year at the last 30 days' pace
    var since: Date?                        // first measurement

    static func make(rows: [String: [HistoryRow]], keys: [String], now: Date, price: Double,
                     calendar: Calendar) -> EnergyOverview {
        var o = EnergyOverview(price: price, machines: keys.map(DashboardSummary.machineName))
        let end = now.timeIntervalSince1970
        let all = keys.flatMap { rows[$0] ?? [] }.filter { $0.watts != nil && $0.time <= end }
        o.since = all.map(\.time).min().map { Date(timeIntervalSince1970: $0) }
        let first = o.since?.timeIntervalSince1970 ?? end

        var spans = [Span(title: "Last 24 hours", hours: 24), Span(title: "Last 7 days", hours: 7 * 24),
                     Span(title: "Last 30 days", hours: 30 * 24)]
        spans.append(Span(title: "All recorded", hours: max(0, end - first) / 3600))
        for key in keys {
            let name = DashboardSummary.machineName(key)
            let mine = (rows[key] ?? []).filter { $0.watts != nil && $0.time <= end }
            if HistoryMath.mostlyChipOnly(mine) { o.chipOnly.insert(name) }
            for i in spans.indices {
                let from = i == spans.count - 1 ? -Double.infinity : end - spans[i].hours * 3600
                let inSpan = mine.filter { $0.time > from }
                spans[i].kWh[name] = HistoryMath.kWh(inSpan)
                spans[i].measuredHours[name] = Double(inSpan.count) / 60
            }
            // The pace of the last 30 days, or of the time since the first measurement if shorter.
            let month = mine.filter { $0.time > end - 30 * 86400 }
            if let start = month.first?.time {
                let days = max(1.0 / 24, (end - start) / 86400)
                o.perYear[name] = HistoryMath.kWh(month) / days * 365
                o.averageWatts[name] = month.compactMap(\.watts).reduce(0, +) / Double(month.count)
            }
            var weekly: [Date: Double] = [:]
            for row in mine where row.time > end - 12 * 7 * 86400 {
                let week = DashboardSummary.barStart(Date(timeIntervalSince1970: row.time), unit: .weekOfYear, calendar: calendar)
                weekly[week, default: 0] += (row.watts ?? 0) / 60 / 1000
            }
            o.weeks += weekly.map { SeriesPoint(date: $0.key, series: name, value: $0.value) }
        }
        o.weeks.sort { ($0.date, o.machines.firstIndex(of: $0.series) ?? 0) < ($1.date, o.machines.firstIndex(of: $1.series) ?? 0) }
        o.spans = spans
        return o
    }
}
