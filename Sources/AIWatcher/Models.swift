import Foundation

enum AgentKind: String, Codable {
    case claude, pi, hermes

    var label: String {
        switch self {
        case .claude: return "Claude"
        case .pi: return "pi"
        case .hermes: return "Hermes"
        }
    }
}

/// What the agent itself reports.
enum RawState: String, Codable {
    case busy      // a turn is running
    case waiting   // blocked on the user (permission prompt, question)
    case idle      // turn finished
    case running   // process is alive, but we cannot see inside it (Hermes)
}

/// What the UI shows: RawState plus whether the user has looked since it finished.
enum DisplayState: Int {
    case needsInput = 0, needsLook, working, running, idle

    var needsAttention: Bool { self == .needsInput || self == .needsLook }
}

struct Session: Identifiable, Equatable {
    var host: String?        // nil = this Mac
    var kind: AgentKind
    var sessionId: String
    var cwd: String
    var project: String      // repo root (or cwd when not in a repo)
    var title: String
    var model: String?       // e.g. "fable-5-2" or a local model id
    var contextTokens: Int?  // tokens in view on the latest reply
    var contextWindow: Int?  // the model's limit, when known
    var pid: Int?
    var memoryMB: Int?       // the agent process and its children
    var preview: String?     // the agent's latest message, or what it is asking
    var state: RawState
    var updatedAt: Date      // last status change
    var startedAt: Date

    var id: String { "\(host ?? "local")|\(kind.rawValue)|\(sessionId)" }
    var groupId: String { "\(host ?? "local")|\(project)" }
}

struct SessionGroup: Identifiable {
    var id: String
    var name: String
    var host: String?
    var sessions: [(session: Session, state: DisplayState)]

    /// Agents in the middle of a turn here: working, or halted on a question. Two or more can
    /// overwrite each other's changes. (Git worktrees are separate folders, so separate groups.)
    var midTurn: Int { sessions.filter { $0.session.state == .busy || $0.session.state == .waiting }.count }
    var clash: String? { midTurn > 1 ? "\(midTurn) agents active in this repo" : nil }
}

func shortAge(_ date: Date, now: Date) -> String {
    let s = max(0, Int(now.timeIntervalSince(date)))
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}

/// Walk up to the enclosing git repo so sessions in subfolders group together.
func projectRoot(for cwd: String) -> String {
    let home = NSHomeDirectory()
    var dir = cwd
    for _ in 0..<12 {
        if dir == home || dir == "/" || dir.isEmpty { break }
        if FileManager.default.fileExists(atPath: dir + "/.git") { return dir }
        dir = (dir as NSString).deletingLastPathComponent
    }
    return cwd
}

/// One reading of a machine's load. Any value can be missing (sensor absent, first sample).
struct MetricSample: Equatable {
    var date: Date
    var cpu: Double?        // percent
    var gpu: Double?        // percent
    var temp: Double?       // hottest CPU die sensor, Celsius
    var memUsed: Double?    // GB
    var memTotal: Double?   // GB
    var power: PowerSample? = nil
}

/// What the metrics script reports about power. `total` is whole-system watts (SMC);
/// `energy` is cumulative joules per part (IOReport), turned into watts between two readings;
/// `watts` comes straight from powermetrics when sudo allows it.
struct PowerReading: Equatable, Decodable {
    var total: Double?
    var energy: [String: Double]?
    var watts: [String: Double]?
}

/// Power at one moment, in watts. `soc` is CPU + GPU + Neural Engine together.
struct PowerSample: Equatable {
    var total: Double?
    var soc: Double?
    var cpu: Double?
    var gpu: Double?
    var dram: Double?

    /// The figure to show: the whole machine when known, else the chip alone.
    var headline: Double? { total ?? soc }
    var isChipOnly: Bool { total == nil && soc != nil }

    /// Watts from a reading and, for the energy counters, the previous counters `seconds` earlier.
    /// Counters that went backwards (a reset) or did not move at all (some Macs only update them
    /// for root) give no figure rather than a false zero.
    static func from(_ r: PowerReading, previous: [String: Double]?, seconds: Double) -> PowerSample? {
        var parts: [String: Double] = [:]
        if let watts = r.watts {
            parts = watts
        } else if let new = r.energy, let old = previous, seconds > 0 {
            var moved = false
            for (part, joules) in new {
                guard let before = old[part], joules >= before else { continue }
                parts[part] = (joules - before) / seconds
                if joules > before { moved = true }
            }
            if !moved { parts = [:] }
        }
        let chip = parts["soc"] ?? {
            let pieces = ["cpu", "gpu", "ane"].compactMap { parts[$0] }
            return pieces.isEmpty ? nil : pieces.reduce(0, +)
        }()
        let sample = PowerSample(total: r.total, soc: chip, cpu: parts["cpu"], gpu: parts["gpu"], dram: parts["dram"])
        return sample.headline == nil ? nil : sample
    }
}

/// A model server found on a machine (Ollama or MLX).
struct LocalModel: Equatable, Decodable {
    var server: String
    var name: String?        // nil: server is up with nothing loaded
    var memGB: Double?
    var port: Int?
}

enum Page: Hashable {
    case sessions
    case machine(String)    // "" = this Mac, otherwise ssh host
}

// MARK: Machine status

/// Memory split the way Activity Monitor splits it, in GiB. The five parts add up to `total`.
struct MemoryBreakdown: Equatable, Decodable {
    var app: Double, wired: Double, compressed: Double, cached: Double, free: Double
    var total: Double, used: Double
}

/// Free and total space on the data volume, in decimal GB as Finder shows them.
struct DiskSpace: Equatable, Decodable {
    var total: Double, free: Double
}

struct BatteryState: Equatable, Decodable {
    var percent: Int
    var onBattery: Bool
}

/// The processes of one app (or agent) together.
struct ProcessGroup: Equatable, Decodable {
    var name: String
    var memGB: Double
    var count: Int
    var ai: Bool            // an agent or model server
}

struct MachineStatus: Equatable {
    var memory: MemoryBreakdown?
    var pressure: String?   // "normal", "warning", "critical"
    var swapUsed: Double?   // GiB
    var swapTotal: Double?
    var disk: DiskSpace?
    var battery: BatteryState?
    var uptime: Double?     // seconds
}

/// How worrying a reading is; the views map this to grey, yellow and red.
enum Level: Equatable {
    case ok, warn, critical

    /// Yellow below 15% free, red below 5%.
    static func storage(free: Double, total: Double) -> Level {
        guard total > 0 else { return .ok }
        let share = free / total
        return share < 0.05 ? .critical : share < 0.15 ? .warn : .ok
    }

    static func pressure(_ name: String?) -> Level {
        switch name {
        case "critical": return .critical
        case "warning": return .warn
        default: return .ok
        }
    }

    /// Red below 10% on battery, yellow below 20%; plugged in is never a worry.
    static func battery(_ b: BatteryState) -> Level {
        guard b.onBattery else { return .ok }
        return b.percent < 10 ? .critical : b.percent < 20 ? .warn : .ok
    }
}

/// "12m", "5h", "18d": the largest whole unit.
func uptimeText(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}
