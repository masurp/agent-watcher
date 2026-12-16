import Foundation

struct TokenTotals: Equatable {
    var fresh = 0       // input sent uncached + input written to cache
    var output = 0
    var cacheRead = 0

    /// Tokens the model actually had to process anew.
    var billed: Int { fresh + output }
}

struct UsageSummary: Equatable {
    var fiveHours = TokenTotals()
    var today = TokenTotals()
    var week = TokenTotals()
}

/// Adds up token counts from Claude Code's transcripts on this Mac. Every model
/// reply is logged with its usage, so this covers all sessions, open or closed,
/// including subagents. It does not know the account's limits.
final class UsageScanner {
    private struct Entry { var date: Date; var totals: TokenTotals }
    private struct FileState { var offset: UInt64; var entries: [String: Entry] }

    private let root = NSHomeDirectory() + "/.claude/projects"
    private var files: [String: FileState] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func scan(now: Date = Date()) -> UsageSummary {
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let fm = FileManager.default
        var live = Set<String>()
        if let walker = fm.enumerator(at: URL(fileURLWithPath: root),
                                      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) {
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = v.contentModificationDate, mtime > weekAgo,
                      let size = v.fileSize else { continue }
                live.insert(url.path)
                read(url.path, size: UInt64(size))
            }
        }
        files = files.filter { live.contains($0.key) }

        let fiveHoursAgo = now.addingTimeInterval(-5 * 3600)
        let midnight = Calendar.current.startOfDay(for: now)
        var summary = UsageSummary()
        // A reply is logged once per content block, and resumed sessions copy
        // history into a new file, so count each message id once.
        var counted = Set<String>()
        for state in files.values {
            for (id, e) in state.entries where e.date > weekAgo && counted.insert(id).inserted {
                summary.week.add(e.totals)
                if e.date > midnight { summary.today.add(e.totals) }
                if e.date > fiveHoursAgo { summary.fiveHours.add(e.totals) }
            }
        }
        return summary
    }

    /// Transcripts are append-only, so only the bytes added since last time are parsed,
    /// in bounded chunks: a first run reads hundreds of MB and must not hold it all.
    private func read(_ path: String, size: UInt64) {
        var state = files[path] ?? FileState(offset: 0, entries: [:])
        if size < state.offset { state = FileState(offset: 0, entries: [:]) }
        guard size > state.offset, let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        let chunkSize = 4 << 20
        while state.offset < size {
            let advanced: Int = autoreleasepool {
                try? fh.seek(toOffset: state.offset)
                guard let data = try? fh.read(upToCount: chunkSize), !data.isEmpty else { return 0 }
                let consumed = parse(data, into: &state.entries)
                // No newline in a full chunk: one enormous line (a request log). Skip past it;
                // its remainder fails to parse and is ignored.
                return consumed > 0 ? consumed : (data.count == chunkSize ? data.count : 0)
            }
            if advanced == 0 { break }   // only a partial last line is left; re-read it next time
            state.offset += UInt64(advanced)
        }
        files[path] = state
    }

    /// Parses the complete lines in `data` and returns how many bytes they cover.
    private func parse(_ data: Data, into entries: inout [String: Entry]) -> Int {
        var start = data.startIndex
        var consumed = 0
        while let newline = data[start...].firstIndex(of: 0x0A) {
            let line = data[start..<newline]
            consumed = newline + 1 - data.startIndex
            start = newline + 1
            // Cheap filter first: most bytes are tool output and request logs.
            guard line.range(of: Self.marker) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  o["type"] as? String == "assistant",
                  let message = o["message"] as? [String: Any],
                  let id = message["id"] as? String,
                  let usage = message["usage"] as? [String: Any],
                  let date = (o["timestamp"] as? String).flatMap(iso.date(from:))
            else { continue }
            func n(_ key: String) -> Int { usage[key] as? Int ?? 0 }
            entries[id] = Entry(date: date, totals: TokenTotals(
                fresh: n("input_tokens") + n("cache_creation_input_tokens"),
                output: n("output_tokens"),
                cacheRead: n("cache_read_input_tokens")))
        }
        return consumed
    }

    private static let marker = Data(#""type":"assistant""#.utf8)
}

private extension TokenTotals {
    mutating func add(_ other: TokenTotals) {
        fresh += other.fresh
        output += other.output
        cacheRead += other.cacheRead
    }
}

func shortTokens(_ n: Int) -> String {
    switch n {
    case ..<1000: return "\(n)"
    case ..<10_000: return String(format: "%.1fk", Double(n) / 1000)
    case ..<1_000_000: return "\(n / 1000)k"
    case ..<10_000_000: return String(format: "%.1fM", Double(n) / 1_000_000)
    case ..<1_000_000_000: return "\(n / 1_000_000)M"
    default: return String(format: "%.1fB", Double(n) / 1_000_000_000)
    }
}

/// One of the plan's usage limits, as Claude Code's Account & usage screen shows it.
struct PlanLimit: Equatable, Identifiable {
    var id: String
    var label: String
    var percent: Double     // 0–100
    var resetsAt: Date?
}

struct PlanLimits: Equatable {
    var fetched: Date
    var items: [PlanLimit]
}

/// Claude Code keeps the last usage figures it fetched from the account in
/// ~/.claude.json (`cachedUsageUtilization`). Reading that file needs no
/// credentials and no network; it is as fresh as Claude Code's last fetch.
enum PlanLimitsReader {
    static let path = NSHomeDirectory() + "/.claude.json"

    static func read(now: Date = Date()) -> PlanLimits? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return parse(data, now: now)
    }

    static func parse(_ data: Data, now: Date = Date()) -> PlanLimits? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = root["cachedUsageUtilization"] as? [String: Any],
              let util = cache["utilization"] as? [String: Any] else { return nil }
        let fetched = (cache["fetchedAtMs"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? now

        var items: [PlanLimit] = []
        if let limits = util["limits"] as? [[String: Any]] {
            for (i, l) in limits.enumerated() {
                let kind = l["kind"] as? String ?? "limit"
                let scope = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                let label: String
                switch kind {
                case "session": label = "Session (5 h)"
                case "weekly_all": label = "Week · all models"
                case "weekly_scoped": label = "Week · \(scope ?? "model")"
                default: label = kind.replacingOccurrences(of: "_", with: " ").capitalized
                }
                let pct = (l["percent_precise"] as? Double) ?? (l["percent"] as? Double) ?? 0
                items.append(limit(id: "\(kind)-\(scope ?? "")-\(i)", label: label, percent: pct,
                                   resets: l["resets_at"] as? String, now: now))
            }
        } else {
            for (key, label) in [("five_hour", "Session (5 h)"), ("seven_day", "Week · all models")] {
                guard let w = util[key] as? [String: Any] else { continue }
                let pct = (w["utilization_precise"] as? Double) ?? (w["utilization"] as? Double) ?? 0
                items.append(limit(id: key, label: label, percent: pct, resets: w["resets_at"] as? String, now: now))
            }
        }
        return items.isEmpty ? nil : PlanLimits(fetched: fetched, items: items)
    }

    /// A window that has reset since Claude Code last looked starts again at zero.
    private static func limit(id: String, label: String, percent: Double, resets: String?, now: Date) -> PlanLimit {
        let date = resets.flatMap(parseDate)
        let pct = (date.map { $0 <= now } ?? false) ? 0 : min(100, max(0, percent))
        return PlanLimit(id: id, label: label, percent: pct, resetsAt: date)
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
