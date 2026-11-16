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
