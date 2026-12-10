import Foundation

/// The time span the history charts cover.
enum DashRange: String, CaseIterable, Identifiable {
    case day = "24 h", week = "7 d", month = "30 d", quarter = "90 d", year = "1 y"
    var id: String { rawValue }

    var seconds: Double {
        switch self {
        case .day: return 86400
        case .week: return 7 * 86400
        case .month: return 30 * 86400
        case .quarter: return 90 * 86400
        case .year: return 365 * 86400
        }
    }

    /// What one bar covers.
    var barUnit: Calendar.Component {
        switch self {
        case .day: return .hour
        case .week, .month, .quarter: return .day
        case .year: return .weekOfYear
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
        case .year: return 86400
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

/// Everything the history page shows, worked out from the stored history for one choice of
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

    var machines: [String] = []             // display names, in order
    var chipOnly: Set<String> = []          // machines whose watts cover the chip only
    var power: [SeriesPoint] = []
    var energy: [SeriesPoint] = []          // kWh per bar and machine
    var cpu: [SeriesPoint] = []
    var gpu: [SeriesPoint] = []
    var temp: [SeriesPoint] = []
    var mem: [SeriesPoint] = []

    static let typeSeries = ["Input", "Cache write", "Output", "Cache read"]
    static let otherModels = "Other"

    static func machineName(_ key: String) -> String { key.isEmpty ? "This Mac" : key }

    /// The start of the hour, day or week a date falls in.
    static func barStart(_ date: Date, unit: Calendar.Component, calendar: Calendar) -> Date {
        calendar.dateInterval(of: unit, for: date)?.start ?? date
    }

    static func make(events all: [UsageEvent], rows: [String: [HistoryRow]], keys: [String],
                     range: DashRange, now: Date, agents: Set<AgentKind>, split: TokenSplit,
                     price: Double, calendar: Calendar = .current) -> DashboardSummary {
        var s = DashboardSummary()
        s.end = now
        s.start = now.addingTimeInterval(-range.seconds)
        let unit = range.barUnit
        func bar(_ date: Date) -> Date { barStart(date, unit: unit, calendar: calendar) }

        // Token use. An hour of use counts if the hour started inside the span.
        let events = all.filter { agents.contains($0.agent) && $0.date >= bar(s.start) && $0.date <= now }
        s.billed = events.reduce(0) { $0 + $1.row.billed }
        s.cacheRead = events.reduce(0) { $0 + $1.row.cacheRead }
        s.replies = events.reduce(0) { $0 + $1.row.messages }
        s.sessions = Set(events.map(\.session)).count

        var byModel: [String: Double] = [:], byProject: [String: Double] = [:]
        for e in events {
            byModel[e.row.model, default: 0] += Double(e.row.billed)
            byProject[e.project, default: 0] += Double(e.row.billed)
        }
        func ranked(_ totals: [String: Double]) -> [Ranked] {
            totals.filter { $0.value > 0 }.map { Ranked(name: $0.key, value: $0.value) }
                .sorted { ($0.value, $1.name) > ($1.value, $0.name) }
        }
        s.models = Array(ranked(byModel).prefix(8))
        s.projects = Array(ranked(byProject).prefix(8))

        // The token chart, divided as asked. Models beyond the three largest are shown together.
        let topModels = s.models.prefix(3).map(\.name)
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
        case .model: s.tokenSeries = topModels + (byModel.count > topModels.count ? [otherModels] : [])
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
            if mine.contains(where: { $0.chipOnly && $0.watts != nil }) { s.chipOnly.insert(name) }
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
        s.energy = points(energyTotals, order: s.machines)
        s.runningHours = minutes.mapValues { Double($0.count) / 60 }
        var runningTotals: [Date: [String: Double]] = [:]
        for (agent, set) in minutes {
            for minute in set {
                runningTotals[bar(Date(timeIntervalSince1970: Double(minute * 60))), default: [:]][agent.title, default: 0] += 1.0 / 60
            }
        }
        s.runningPoints = points(runningTotals, order: agentOrder)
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
