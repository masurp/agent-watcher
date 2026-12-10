import Foundation

/// Token use of one model in one hour of one session file.
struct UsageRow: Equatable, Codable {
    var hour: Double        // epoch second the hour starts at
    var model: String
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var messages = 0

    init(hour: Double, model: String, input: Int = 0, output: Int = 0, cacheRead: Int = 0,
         cacheWrite: Int = 0, messages: Int = 0) {
        self.hour = hour; self.model = model; self.input = input; self.output = output
        self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.messages = messages
    }

    // Stored as a compact array, the way the scanner prints it.
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        hour = try c.decode(Double.self)
        model = try c.decode(String.self)
        input = try c.decode(Int.self); output = try c.decode(Int.self)
        cacheRead = try c.decode(Int.self); cacheWrite = try c.decode(Int.self)
        messages = try c.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(hour); try c.encode(model)
        for n in [input, output, cacheRead, cacheWrite, messages] { try c.encode(n) }
    }

    /// Tokens the model had to process anew: everything except cache reads.
    var billed: Int { input + output + cacheWrite }
}

/// What one session file (a chat, or a subagent of one) used.
struct UsageFile: Equatable, Codable {
    var id: String
    var agent: String
    var project: String
    var rows: [UsageRow]
}

/// One hour of one model in one session, with where it came from: what the dashboard adds up.
struct UsageEvent: Equatable {
    var host: String        // "" = this Mac
    var agent: AgentKind
    var session: String
    var project: String
    var row: UsageRow
    var date: Date { Date(timeIntervalSince1970: row.hour) }
}

/// Token use over time, per agent, model and project. Rebuilt from the session files of
/// Claude Code and pi on every watched machine, and kept on disk: the agents delete old
/// session files, the history here stays.
final class UsageHistory {
    private struct Saved: Codable {
        var files: [String: UsageFile] = [:]        // "<host>|<file id>"
        var scanned: [String: Double] = [:]         // host -> that machine's clock at its last scan
    }
    private struct Output: Decodable { let now: Double; let files: [UsageFile] }

    private let url: URL
    private var saved = Saved()
    private let lock = NSLock()

    init(url: URL = HistoryStore.defaultFolder.appendingPathComponent("usage.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = old
        }
    }

    /// Scans the session files changed since the last scan on this Mac (`nil`) or a host.
    func refresh(host: String?) {
        let key = host ?? ""
        lock.lock(); let since = saved.scanned[key] ?? 0; lock.unlock()
        // A minute of overlap, so a file written during the last scan is not missed.
        guard case .success(let data) = Remote.run(host: host, script: Self.script,
                                                   args: [String(Int(max(0, since - 60)))]),
              let output = try? JSONDecoder().decode(Output.self, from: data) else { return }
        lock.lock()
        merge(output.files, host: key, now: output.now)
        let copy = saved
        lock.unlock()
        if let data = try? JSONEncoder().encode(copy) { try? data.write(to: url, options: .atomic) }
    }

    /// A rescanned file replaces what was known about it; files not in the scan are kept.
    func merge(_ files: [UsageFile], host: String, now: Double) {
        for file in files { saved.files["\(host)|\(file.id)"] = file }
        saved.scanned[host] = now
    }

    func events() -> [UsageEvent] {
        lock.lock(); defer { lock.unlock() }
        return saved.files.flatMap { key, file -> [UsageEvent] in
            guard let agent = AgentKind(rawValue: file.agent) else { return [] }
            let host = String(key.prefix(while: { $0 != "|" }))
            return file.rows.map { UsageEvent(host: host, agent: agent, session: key, project: file.project, row: $0) }
        }
    }

    // Must stay compatible with the system Python (3.9).
    static let script = #"""
import calendar, json, os, re, sys, time

# Token use per session file, per hour and model. Stateless and read-only: the app keeps the
# results, so files deleted later (Claude Code removes old transcripts) stay in its history.
# argv[1]: only files modified after this epoch second (0 = all).

HOME = os.path.expanduser("~")
STAMP = re.compile(r"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)")


def hour_of(stamp):
    """ISO-8601 UTC timestamp -> epoch second of the start of its hour, or None."""
    m = STAMP.match(stamp) if isinstance(stamp, str) else None
    if not m:
        return None
    y, mo, d, h = (int(m.group(i)) for i in range(1, 5))
    try:
        return calendar.timegm((y, mo, d, h, 0, 0))
    except (ValueError, OverflowError):
        return None


def num(value):
    return value if isinstance(value, int) and not isinstance(value, bool) and value > 0 else 0


def claude_entry(o):
    """One transcript line -> (message id, hour, model, [input, output, cacheRead, cacheWrite]) or None."""
    if o.get("type") != "assistant":
        return None
    message = o.get("message")
    if not isinstance(message, dict) or not isinstance(message.get("usage"), dict):
        return None
    hour, usage = hour_of(o.get("timestamp")), message["usage"]
    if hour is None or not message.get("id"):
        return None
    return (message["id"], hour, message.get("model") or "unknown",
            [num(usage.get("input_tokens")), num(usage.get("output_tokens")),
             num(usage.get("cache_read_input_tokens")), num(usage.get("cache_creation_input_tokens"))])


def pi_entry(o):
    message = o.get("message")
    if o.get("type") != "message" or not isinstance(message, dict) or message.get("role") != "assistant":
        return None
    usage, hour = message.get("usage"), hour_of(o.get("timestamp"))
    if not isinstance(usage, dict) or hour is None or not o.get("id"):
        return None
    return (o["id"], hour, message.get("model") or "unknown",
            [num(usage.get("input")), num(usage.get("output")), num(usage.get("cacheRead")), num(usage.get("cacheWrite"))])


def scan_file(path, entry, marker):
    """-> (cwd or None, {message id: (hour, model, tokens)}). A reply logged several times counts once."""
    cwd, found = None, {}
    with open(path, "rb") as f:
        for line in f:
            if cwd is None and b'"cwd"' in line[:4000]:
                m = re.search(rb'"cwd":\s*"((?:[^"\\]|\\.)*)"', line[:4000])
                if m:
                    try:
                        cwd = json.loads(b'"' + m.group(1) + b'"')
                    except ValueError:
                        pass
            if marker not in line:
                continue
            try:
                o = json.loads(line)
            except ValueError:
                continue
            e = entry(o) if isinstance(o, dict) else None
            if e:
                found[e[0]] = e[1:]
    return cwd, found


def rows_of(found):
    """{id: (hour, model, tokens)} -> [[hour, model, input, output, cacheRead, cacheWrite, messages]]."""
    totals = {}
    for hour, model, tokens in found.values():
        t = totals.setdefault((hour, model), [0, 0, 0, 0, 0])
        for i in range(4):
            t[i] += tokens[i]
        t[4] += 1
    return [[hour, model] + totals[(hour, model)] for hour, model in sorted(totals)]


SOURCES = (("claude", os.path.join(HOME, ".claude", "projects"), claude_entry, b'"usage"'),
           ("pi", os.path.join(HOME, ".pi", "agent", "sessions"), pi_entry, b'"usage"'))


def scan(since, sources=SOURCES):
    files = []
    for agent, root, entry, marker in sources:
        for folder, _, names in os.walk(root):
            for name in names:
                path = os.path.join(folder, name)
                try:
                    if not name.endswith(".jsonl") or os.path.getmtime(path) <= since:
                        continue
                    cwd, found = scan_file(path, entry, marker)
                except OSError:
                    continue
                if found:
                    # Subagent transcripts sit below their session's folder: same project.
                    top = os.path.relpath(path, root).split(os.sep)[0]
                    files.append({"id": os.path.relpath(path, root), "agent": agent,
                                  "project": os.path.basename(cwd.rstrip("/")) if cwd else top,
                                  "rows": rows_of(found)})
    return files


if __name__ == "__main__":
    since = float(sys.argv[1]) if len(sys.argv) > 1 else 0
    print(json.dumps({"now": time.time(), "files": scan(since)}, separators=(",", ":")))
"""#
}
