import Foundation

/// One line of a machine's history file: a measurement covering about a minute.
/// The format is shared with the recorder in the metrics script (`history_line`).
struct HistoryRow: Equatable {
    var time: Double            // epoch seconds
    var cpu: Double?            // percent
    var gpu: Double?            // percent
    var temp: Double?           // Celsius
    var mem: Double?            // GB used
    var watts: Double?
    var chipOnly = false        // watts covers CPU + GPU + Neural Engine, not the whole machine
    var agents: [AgentKind: AgentLoad] = [:]

    static let agentOrder: [AgentKind] = [.claude, .pi, .hermes]

    init(time: Double, cpu: Double? = nil, gpu: Double? = nil, temp: Double? = nil, mem: Double? = nil,
         watts: Double? = nil, chipOnly: Bool = false, agents: [AgentKind: AgentLoad] = [:]) {
        self.time = time; self.cpu = cpu; self.gpu = gpu; self.temp = temp; self.mem = mem
        self.watts = watts; self.chipOnly = chipOnly; self.agents = agents
    }

    /// Nil for anything that is not a complete line (a torn write, a foreign file).
    init?(line: Substring) {
        let cells = line.split(separator: ",", omittingEmptySubsequences: false)
        guard cells.count == 13, let time = Double(cells[0]), time > 0 else { return nil }
        self.time = time
        cpu = Double(cells[1]); gpu = Double(cells[2]); temp = Double(cells[3]); mem = Double(cells[4])
        watts = Double(cells[5])
        chipOnly = cells[6] == "1"
        for (i, agent) in Self.agentOrder.enumerated() {
            guard let count = Int(cells[7 + i * 2]), let load = Double(cells[8 + i * 2]) else { return nil }
            if count > 0 { agents[agent] = AgentLoad(count: count, cpu: load) }
        }
    }

    var line: String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
        var cells = [String(Int(time)), f(cpu), f(gpu), f(temp), f(mem), f(watts), chipOnly ? "1" : "0"]
        for agent in Self.agentOrder {
            let load = agents[agent] ?? AgentLoad(count: 0, cpu: 0)
            cells += [String(load.count), String(format: "%.1f", load.cpu)]
        }
        return cells.joined(separator: ",")
    }

    static func parse(_ text: String) -> [HistoryRow] {
        text.split(separator: "\n").compactMap(HistoryRow.init(line:))
    }
}

struct AgentLoad: Equatable {
    var count: Int      // processes
    var cpu: Double     // summed percent
}

/// Collects the app's own samples of one machine and hands back one averaged row per minute.
struct MinuteAverager {
    private var minute: Int?
    private var samples: [MetricSample] = []
    private var agents: [AgentKind: AgentLoad] = [:]

    /// Returns the finished row when `sample` starts a new minute.
    mutating func add(_ sample: MetricSample, agents found: [AgentKind: AgentLoad]?) -> HistoryRow? {
        let current = Int(sample.date.timeIntervalSince1970) / 60
        var finished: HistoryRow?
        if let minute, minute != current {
            finished = row(minute: minute)
            samples = []
            agents = [:]
        }
        minute = current
        samples.append(sample)
        // The highest count seen in the minute: an agent that ran at all counts as running.
        for (agent, load) in found ?? [:] where load.count > 0 {
            let old = agents[agent] ?? AgentLoad(count: 0, cpu: 0)
            agents[agent] = AgentLoad(count: max(old.count, load.count), cpu: max(old.cpu, load.cpu))
        }
        return finished
    }

    private func row(minute: Int) -> HistoryRow {
        func mean(_ values: [Double?]) -> Double? {
            let known = values.compactMap { $0 }
            return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        }
        let power = samples.compactMap(\.power)
        return HistoryRow(time: Double(minute * 60), cpu: mean(samples.map(\.cpu)), gpu: mean(samples.map(\.gpu)),
                          temp: mean(samples.map(\.temp)), mem: mean(samples.map(\.memUsed)),
                          watts: mean(power.map(\.headline)), chipOnly: power.contains { $0.isChipOnly },
                          agents: agents)
    }
}

/// The history files, in Application Support. Per machine there is either a copy of the file
/// its own recorder writes (`<host>.csv`), or rows the app measured itself (`<host>.app.csv`,
/// `local.csv`), which have gaps whenever the app was not running or could not reach the host.
final class HistoryStore {
    let folder: URL
    /// Remote hosts whose own recorder file was found; the app's rows are not needed for them.
    private(set) var recorded = Set<String>()

    init(folder: URL = HistoryStore.defaultFolder) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// AIWATCHER_DATA points tests and debugging at another folder.
    static var defaultFolder: URL {
        if let path = ProcessInfo.processInfo.environment["AIWATCHER_DATA"] { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI Watcher/history")
    }

    private func mirror(_ host: String) -> URL { folder.appendingPathComponent("\(host).csv") }
    private func own(_ key: String) -> URL {
        folder.appendingPathComponent(key.isEmpty ? "local.csv" : "\(key).app.csv")
    }

    /// Appends a row the app measured itself. `key` is "" for this Mac.
    func append(_ row: HistoryRow, key: String) {
        guard !recorded.contains(key) else { return }
        Self.append(Data((row.line + "\n").utf8), to: own(key))
    }

    /// Fetches what the host's recorder has written since the last fetch. False if it has none.
    @discardableResult
    func fetch(host: String) -> Bool {
        let url = mirror(host)
        let have = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard case .success(let data) = Remote.run(host: host, script: Self.fetchScript, args: [String(have)]),
              let head = data.firstIndex(of: 0x0A) else { return false }
        let status = String(decoding: data[..<head], as: UTF8.self)
        let body = data[(head + 1)...]
        switch status {
        case "append": Self.append(body, to: url)
        case "replace": try? Data(body).write(to: url)     // the remote file was replaced or cut
        default: return false                              // "none": no recorder on that host
        }
        recorded.insert(host)
        return true
    }

    /// Every row for a machine from `since` on, oldest first.
    func load(key: String, since: Date) -> [HistoryRow] {
        var rows: [HistoryRow] = []
        let files = key.isEmpty ? [own(key)] : [mirror(key), own(key)]
        for url in files {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            rows += HistoryRow.parse(text).filter { $0.time >= since.timeIntervalSince1970 }
        }
        // Where the recorder and the app both measured a minute, the first read (the recorder) wins.
        var seen = Set<Int>()
        return rows.filter { seen.insert(Int($0.time) / 60).inserted }.sorted { $0.time < $1.time }
    }

    private static func append(_ data: Data, to url: URL) {
        guard !data.isEmpty else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// Prints "append" and the complete lines after byte `argv[1]`, "replace" and the whole file
    /// if it is now shorter than that, or "none" if the host has no history file.
    static let fetchScript = #"""
import os, sys
path = os.path.expanduser("~/.aiwatcher/history.csv")
have = int(sys.argv[1]) if len(sys.argv) > 1 else 0
out = sys.stdout.buffer
if not os.path.exists(path):
    out.write(b"none\n")
else:
    with open(path, "rb") as f:
        size = os.fstat(f.fileno()).st_size
        out.write(b"replace\n" if size < have else b"append\n")
        f.seek(0 if size < have else have)
        data = f.read()
        out.write(data[:data.rfind(b"\n") + 1])
"""#
}

// MARK: Summaries

/// History rows of one machine averaged over a span of time.
struct HistoryBucket: Equatable {
    var start: Date
    var cpu: Double?
    var gpu: Double?
    var temp: Double?
    var mem: Double?
    var watts: Double?
    var minutes = 0             // measured minutes in the span
}

enum HistoryMath {
    /// Averages rows into consecutive spans of `seconds`, aligned to multiples of it.
    /// Spans without rows are left out, so a chart shows them as gaps.
    static func buckets(_ rows: [HistoryRow], seconds: Double) -> [HistoryBucket] {
        guard seconds > 0 else { return [] }
        var grouped: [Int: [HistoryRow]] = [:]
        for row in rows { grouped[Int((row.time / seconds).rounded(.down)), default: []].append(row) }
        func mean(_ values: [Double?]) -> Double? {
            let known = values.compactMap { $0 }
            return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        }
        return grouped.keys.sorted().map { index in
            let rows = grouped[index] ?? []
            return HistoryBucket(start: Date(timeIntervalSince1970: Double(index) * seconds),
                                 cpu: mean(rows.map(\.cpu)), gpu: mean(rows.map(\.gpu)), temp: mean(rows.map(\.temp)),
                                 mem: mean(rows.map(\.mem)), watts: mean(rows.map(\.watts)), minutes: rows.count)
        }
    }

    /// Energy in kWh. Each row stands for one minute at its wattage; unmeasured minutes count as nothing.
    static func kWh(_ rows: [HistoryRow]) -> Double {
        rows.compactMap(\.watts).reduce(0, +) / 60 / 1000
    }

    /// Whether a machine's power figures are mostly the chip only. A whole-machine sensor that
    /// misses a reading now and then falls back to the chip for that minute; that does not count.
    static func mostlyChipOnly(_ rows: [HistoryRow]) -> Bool {
        let measured = rows.filter { $0.watts != nil }
        return !measured.isEmpty && measured.filter(\.chipOnly).count * 2 > measured.count
    }

    /// Hours in which each agent had at least one process, on any of the machines given.
    static func runningHours(_ machines: [[HistoryRow]]) -> [AgentKind: Double] {
        var minutes: [AgentKind: Set<Int>] = [:]
        for rows in machines {
            for row in rows {
                for agent in row.agents.keys { minutes[agent, default: []].insert(Int(row.time) / 60) }
            }
        }
        return minutes.mapValues { Double($0.count) / 60 }
    }
}
