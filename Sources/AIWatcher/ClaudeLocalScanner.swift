import Darwin
import Foundation

/// Reads Claude Code's own session registry: one `~/.claude/sessions/<pid>.json`
/// per running process, carrying cwd, session id and a live busy/idle status.
final class ClaudeLocalScanner {
    private struct Info {
        var mtime: Date, size: UInt64
        var title: String?, model: String?, contextTokens: Int?, preview: String?
    }

    private let home = NSHomeDirectory()
    private var infoCache: [String: Info] = [:]
    private var rootCache: [String: String] = [:]
    private var lastParsed: [String: Date] = [:]
    private var windows: (stamp: Date, byModel: [String: Int]) = (.distantPast, [:])

    func scan() -> [Session] {
        let dir = home + "/.claude/sessions"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        loadContextWindows()
        var result: [Session] = []
        for name in names where name.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + name),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let pid = o["pid"] as? Int,
                  let sessionId = o["sessionId"] as? String,
                  let cwd = o["cwd"] as? String,
                  o["spare"] as? Bool != true,
                  isLiveClaude(pid: pid)
            else { continue }

            let started = (o["startedAt"] as? Double) ?? 0
            let updated = (o["statusUpdatedAt"] as? Double) ?? (o["updatedAt"] as? Double) ?? started
            let waitingFor = o["waitingFor"] as? String
            let status = o["status"] as? String
            let state: RawState =
                (waitingFor?.isEmpty == false || status == "waiting") ? .waiting
                : status == "busy" ? .busy : .idle

            let userName = (o["nameSource"] as? String) == "user" ? o["name"] as? String : nil
            let info = transcriptInfo(cwd: cwd, sessionId: sessionId)
            let title = userName ?? info?.title ?? "New session"

            let root = rootCache[cwd] ?? projectRoot(for: cwd)
            rootCache[cwd] = root

            result.append(Session(
                host: nil, kind: .claude, sessionId: sessionId, cwd: cwd, project: root,
                title: title, model: info?.model,
                contextTokens: info?.contextTokens,
                contextWindow: info?.model.flatMap { windows.byModel["claude-" + $0] },
                pid: pid, memoryMB: Self.treeMemoryMB(pid: Int32(pid)),
                preview: waitingFor.flatMap { $0.isEmpty ? nil : "Waiting for: \($0)" } ?? info?.preview,
                state: state,
                updatedAt: Date(timeIntervalSince1970: updated / 1000),
                startedAt: Date(timeIntervalSince1970: started / 1000)))
        }
        return result
    }

    /// Physical footprint of a process and its descendants (shells, MCP servers).
    /// Footprint includes compressed memory, which RSS leaves out.
    static func treeMemoryMB(pid: Int32) -> Int? {
        var total: UInt64 = 0
        var todo = [pid]
        var seen = Set<Int32>()
        while let cur = todo.popLast(), seen.count < 200 {
            guard seen.insert(cur).inserted else { continue }
            var info = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(cur, RUSAGE_INFO_V2, $0)
                }
            }
            if ok == 0 { total += info.ri_phys_footprint }
            var kids = [Int32](repeating: 0, count: 256)
            let n = proc_listchildpids(cur, &kids, Int32(kids.count * MemoryLayout<Int32>.size))
            if n > 0 { todo += kids.prefix(min(Int(n), kids.count)).filter { $0 > 0 } }
        }
        // Rounded so small fluctuations do not redraw the list every scan.
        return total > 0 ? Int(total >> 20) / 10 * 10 : nil
    }

    /// Registry files outlive crashed processes, and pids get reused.
    func isLiveClaude(pid: Int) -> Bool {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buf, UInt32(buf.count)) > 0 else { return false }
        return String(cString: buf).lowercased().contains("claude")
    }

    /// Claude Code caches its model catalog on disk, including each model's input limit.
    private func loadContextWindows() {
        let dir = home + "/.claude/cache/model-catalog"
        let fm = FileManager.default
        let newest = ((try? fm.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .compactMap { name -> (String, Date)? in
                let path = dir + "/" + name
                guard let m = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                else { return nil }
                return (path, m)
            }
            .max { $0.1 < $1.1 }
        guard let newest, newest.1 != windows.stamp,
              let data = fm.contents(atPath: newest.0),
              let root = try? JSONSerialization.jsonObject(with: data) else { return }
        var found: [String: Int] = [:]
        func walk(_ node: Any) {
            if let d = node as? [String: Any] {
                if let id = d["id"] as? String, let runtime = d["runtime"] as? [String: Any],
                   let limit = runtime["max_input_tokens"] as? Int {
                    found[id] = limit
                }
                d.values.forEach(walk)
            } else if let a = node as? [Any] {
                a.forEach(walk)
            }
        }
        walk(root)
        windows = (newest.1, found)
    }

    private func transcriptInfo(cwd: String, sessionId: String) -> Info? {
        let encoded = String(cwd.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-"
        })
        let path = "\(home)/.claude/projects/\(encoded)/\(sessionId).jsonl"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.uint64Value
        else { return nil }
        if let c = infoCache[path] {
            if c.mtime == mtime && c.size == size { return c }
            // A busy session appends constantly; its details need not be fresher than this.
            if let parsed = lastParsed[path], Date().timeIntervalSince(parsed) < 6 { return c }
        }
        lastParsed[path] = Date()

        // Transcripts reach many MB; title, model and usage are re-logged every turn,
        // so the tail suffices. Searching stays on raw bytes: decoding a megabyte into
        // a String every few seconds is what made this expensive.
        var info = Info(mtime: mtime, size: size)
        if let fh = FileHandle(forReadingAtPath: path) {
            let window: UInt64 = 1 << 20
            try? fh.seek(toOffset: size > window ? size - window : 0)
            let data = (try? fh.readToEnd()) ?? Data()
            try? fh.close()
            info.title = Self.titleMarkers.lazy.compactMap { marker in
                Self.text(after: marker, in: data, limit: 2000).flatMap(Self.jsonString)
            }.first
            info.model = Self.text(after: #""model":"claude-"#, in: data, limit: 64)?
                .split(separator: "\"").first.map(String.init)
            info.contextTokens = Self.text(after: #""usage":{"#, in: data, limit: 400)
                .flatMap(Self.contextTokens)
            info.preview = Self.preview(in: data)
        }
        // A tail full of large entries can miss these; keep what we had.
        let old = infoCache[path]
        info.title = info.title ?? old?.title
        info.model = info.model ?? old?.model
        info.contextTokens = info.contextTokens ?? old?.contextTokens
        info.preview = info.preview ?? old?.preview
        infoCache[path] = info
        return info
    }

    /// The text following the last occurrence of `marker`, capped at `limit` bytes.
    private static func text(after marker: String, in data: Data, limit: Int) -> String? {
        guard let r = data.range(of: Data(marker.utf8), options: .backwards) else { return nil }
        let end = min(r.upperBound + limit, data.endIndex)
        return String(decoding: data[r.upperBound..<end], as: UTF8.self)
    }

    /// Everything the model had in view on its latest reply: fresh input, cached
    /// input (written and read) and the reply itself. `usage` starts inside the usage object.
    private static func contextTokens(_ usage: String) -> Int? {
        guard usage.hasPrefix(#""input_tokens":"#) else { return nil }
        var total = 0
        for key in ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"] {
            guard let k = usage.range(of: "\"\(key)\":") else { continue }
            total += Int(usage[k.upperBound...].prefix { $0.isNumber }) ?? 0
        }
        return total > 0 ? total : nil
    }

    /// The latest thing the agent said; a pending question wins over earlier prose.
    private static func preview(in data: Data) -> String? {
        let prefix = Data(#"{"parentUuid""#.utf8)
        let marker = Data(#""type":"assistant""#.utf8)
        var tool: String?
        var tried = 0
        var end = data.endIndex
        while end > data.startIndex, tried <= 60 {
            let start = data[..<end].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let line = data[start..<end]
            end = start > data.startIndex ? start - 1 : data.startIndex
            guard line.starts(with: prefix), line.range(of: marker) != nil else { continue }
            tried += 1
            guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true,
                  let content = (o["message"] as? [String: Any])?["content"] as? [[String: Any]]
            else { continue }
            for block in content.reversed() {
                if block["type"] as? String == "text", let t = block["text"] as? String, let c = clip(t) {
                    return c
                }
                if block["type"] as? String == "tool_use", tool == nil {
                    tool = block["name"] as? String ?? "a tool"
                    if tool == "AskUserQuestion",
                       let questions = (block["input"] as? [String: Any])?["questions"] as? [[String: Any]],
                       let q = questions.first?["question"] as? String, let c = clip("Asks: " + q) {
                        return c
                    }
                }
            }
        }
        return tool.map { "Using \($0)" }
    }

    private static func clip(_ text: String) -> String? {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if flat.isEmpty { return nil }
        return flat.count > 200 ? flat.prefix(200) + "…" : flat
    }

    private static let titleMarkers = [
        #"{"type":"custom-title","customTitle":"#,
        #"{"type":"ai-title","aiTitle":"#,
        #"{"type":"last-prompt","lastPrompt":"#,
    ]

    /// Decode the JSON string literal that `text` begins with.
    private static func jsonString(_ text: String) -> String? {
        guard text.first == "\"" else { return nil }
        var i = text.index(after: text.startIndex)
        var escaped = false
        while i < text.endIndex {
            let ch = text[i]
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "\"" {
                let value = try? JSONSerialization.jsonObject(
                    with: Data(text[...i].utf8), options: .fragmentsAllowed)
                let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return s?.isEmpty == false ? s : nil
            }
            i = text.index(after: i)
        }
        return nil
    }
}
