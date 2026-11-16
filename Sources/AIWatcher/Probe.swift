import Foundation

/// Runs a Python script on this Mac, or pipes it over ssh to a remote host.
enum Remote {
    struct Failure: Error { let message: String }

    static func run(host: String?, script: String, args: [String] = []) -> Result<Data, Failure> {
        let p = Process()
        if let host {
            guard host.range(of: #"^[A-Za-z0-9_][A-Za-z0-9._@-]*$"#, options: .regularExpression) != nil
            else { return .failure(Failure(message: "invalid host name")) }
            // Unix socket paths are capped near 100 bytes, so this has to live somewhere short.
            let sockets = "/tmp/aiwatcher-\(getuid())"
            try? FileManager.default.createDirectory(
                atPath: sockets, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            p.arguments = [
                "-o", "BatchMode=yes", "-o", "ConnectTimeout=6",
                // Reuse one connection across polls instead of a handshake every time.
                "-o", "ControlMaster=auto", "-o", "ControlPersist=300",
                "-o", "ControlPath=\(sockets)/%C",
                host,
                "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin python3 - "
                    + args.joined(separator: " "),
            ]
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-"] + args
        }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        do { try p.run() } catch { return .failure(Failure(message: error.localizedDescription)) }

        DispatchQueue.global().asyncAfter(deadline: .now() + 25) { if p.isRunning { p.terminate() } }
        stdin.fileHandleForWriting.write(Data(script.utf8))
        try? stdin.fileHandleForWriting.close()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard p.terminationStatus == 0 else {
            let lines = String(decoding: err, as: UTF8.self).split(separator: "\n")
            return .failure(Failure(message: lines.last.map(String.init) ?? "no response"))
        }
        return .success(out)
    }
}

/// Runs a small Python script that reports agent sessions on whichever machine it
/// executes on: locally, or piped over ssh to a remote host. Nothing is installed
/// on the remote; the script is read-only and needs only the system python3.
enum Probe {
    typealias Failure = Remote.Failure

    private struct Output: Decodable {
        struct Item: Decodable {
            let kind: String, id: String, cwd: String, project: String, title: String
            let status: String, updatedAt: Double, startedAt: Double
            let model: String?
            let contextTokens: Int?, contextWindow: Int?
            let pid: Int?, memoryMB: Int?, preview: String?
        }
        let sessions: [Item]
    }

    static func run(host: String?, kinds: [String]) -> Result<[Session], Failure> {
        switch Remote.run(host: host, script: script, args: kinds) {
        case .failure(let failure): return .failure(failure)
        case .success(let out):
            guard let decoded = try? JSONDecoder().decode(Output.self, from: out) else {
                return .failure(Failure(message: "unreadable response"))
            }
            return .success(decoded.sessions.compactMap { item in
                guard let kind = AgentKind(rawValue: item.kind) else { return nil }
                return Session(
                    host: host, kind: kind, sessionId: item.id, cwd: item.cwd, project: item.project,
                    title: item.title, model: item.model,
                    contextTokens: item.contextTokens, contextWindow: item.contextWindow,
                    pid: item.pid, memoryMB: item.memoryMB, preview: item.preview,
                    state: RawState(rawValue: item.status) ?? .running,
                    updatedAt: Date(timeIntervalSince1970: item.updatedAt / 1000),
                    startedAt: Date(timeIntervalSince1970: item.startedAt / 1000))
            })
        }
    }

    // Must stay compatible with the system Python (3.9).
    static let script = #"""
import calendar, ctypes, ctypes.util, glob, json, os, re, subprocess, sys, time

HOME = os.path.expanduser("~")
WANT = set(sys.argv[1:]) or {"claude", "pi", "hermes"}


def processes():
    env = dict(os.environ, LC_ALL="C")
    out = subprocess.run(["ps", "-axwwo", "pid=,ppid=,%cpu=,user=,lstart=,command="],
                         capture_output=True, text=True, env=env).stdout
    procs = {}
    for line in out.splitlines():
        p = line.split(None, 9)
        if len(p) < 10:
            continue
        try:
            start = time.mktime(time.strptime(" ".join(p[4:9]), "%a %b %d %H:%M:%S %Y"))
            procs[int(p[0])] = {"pid": int(p[0]), "ppid": int(p[1]), "cpu": float(p[2].replace(",", ".")),
                                "user": p[3], "start": start, "cmd": p[9]}
        except ValueError:
            continue
    return procs


_libc = ctypes.CDLL(ctypes.util.find_library("c"))


def footprint_mb(pid):
    # phys_footprint counts compressed memory too, unlike RSS. Own processes only.
    buf = (ctypes.c_uint64 * 40)()
    if _libc.proc_pid_rusage(int(pid), 2, buf) != 0:
        return 0
    return int(buf[9] // (1 << 20))


def tree_memory_mb(pid, procs):
    kids = {}
    for p in procs.values():
        kids.setdefault(p["ppid"], []).append(p["pid"])
    total, todo, seen = 0, [pid], set()
    while todo and len(seen) < 200:
        cur = todo.pop()
        if cur in seen:
            continue
        seen.add(cur)
        total += footprint_mb(cur)
        todo += kids.get(cur, [])
    return total or None


def clip(text):
    text = " ".join((text or "").split())
    return (text[:200] + "…") if len(text) > 200 else (text or None)


def cwd_of(pid):
    try:
        out = subprocess.run(["/usr/sbin/lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"],
                             capture_output=True, text=True).stdout
    except OSError:
        return ""
    for line in out.splitlines():
        if line.startswith("n"):
            return line[1:]
    return ""


def project_root(cwd):
    d = cwd
    for _ in range(12):
        if not d or d == HOME or d == "/":
            break
        if os.path.exists(os.path.join(d, ".git")):
            return d
        d = os.path.dirname(d)
    return cwd


def iso_ms(ts):
    try:
        return calendar.timegm(time.strptime(ts[:19], "%Y-%m-%dT%H:%M:%S")) * 1000
    except (TypeError, ValueError):
        return None


# ---- Claude Code: ~/.claude/sessions/<pid>.json is a live registry ----

def claude_info(cwd, sid):
    path = os.path.join(HOME, ".claude", "projects", re.sub(r"[^A-Za-z0-9]", "-", cwd), sid + ".jsonl")
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - (1 << 20)))
            data = f.read().decode("utf-8", "replace")
    except OSError:
        return None, None, None, None
    preview = claude_preview(data)
    model = None
    i = data.rfind('"model":"claude-')
    if i >= 0:
        model = data[i + 16:i + 80].split('"')[0] or None
    context = None
    i = data.rfind('"usage":{"input_tokens":')
    if i >= 0:
        context = sum(int(n) for n in re.findall(
            r'"(?:input_tokens|cache_creation_input_tokens|cache_read_input_tokens|output_tokens)":(\d+)',
            data[i:i + 400])[:4]) or None
    for marker in ('{"type":"custom-title","customTitle":', '{"type":"ai-title","aiTitle":',
                   '{"type":"last-prompt","lastPrompt":'):
        i = data.rfind(marker)
        if i >= 0:
            try:
                value = json.JSONDecoder().raw_decode(data[i + len(marker):])[0]
                if isinstance(value, str) and value.strip():
                    return value.strip(), model, context, preview
            except ValueError:
                pass
    return None, model, context, preview


def claude_preview(data):
    # Latest thing the agent said; a pending question wins over earlier prose.
    tool, tried = None, 0
    for line in reversed(data.split("\n")):
        if not line.startswith('{"parentUuid"') or '"type":"assistant"' not in line:
            continue
        tried += 1
        if tried > 60:
            break
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if o.get("type") != "assistant" or o.get("isSidechain"):
            continue
        for block in reversed((o.get("message") or {}).get("content") or []):
            if not isinstance(block, dict):
                continue
            if block.get("type") == "text" and (block.get("text") or "").strip():
                return clip(block["text"])
            if block.get("type") == "tool_use" and tool is None:
                tool = block.get("name") or "a tool"
                if tool == "AskUserQuestion":
                    try:
                        return clip("Asks: " + block["input"]["questions"][0]["question"])
                    except (KeyError, IndexError, TypeError):
                        pass
    return ("Using " + tool) if tool else None


def claude_windows():
    # Claude Code caches its model catalog, including each model's input limit.
    found = {}
    paths = glob.glob(os.path.join(HOME, ".claude", "cache", "model-catalog", "*.json"))
    if not paths:
        return found
    try:
        with open(max(paths, key=os.path.getmtime)) as f:
            text = f.read()
    except OSError:
        return found
    for m in re.finditer(r'"id":"(claude-[^"]+)"', text):
        limit = re.search(r'"max_input_tokens":(\d+)', text[m.end():m.end() + 4000])
        if limit and m.group(1) not in found:
            found[m.group(1)] = int(limit.group(1))
    return found


def claude(procs):
    found = []
    windows = claude_windows()
    for path in glob.glob(os.path.join(HOME, ".claude", "sessions", "*.json")):
        try:
            with open(path) as f:
                o = json.load(f)
            pid, sid, cwd = o["pid"], o["sessionId"], o["cwd"]
        except (OSError, ValueError, KeyError):
            continue
        if o.get("spare") is True or pid not in procs or "claude" not in procs[pid]["cmd"].lower():
            continue
        started = o.get("startedAt") or 0
        status = o.get("status")
        state = "waiting" if (o.get("waitingFor") or status == "waiting") else \
                "busy" if status == "busy" else "idle"
        name = o.get("name") if o.get("nameSource") == "user" else None
        title, model, context, preview = claude_info(cwd, sid)
        found.append({"kind": "claude", "id": sid, "cwd": cwd, "project": project_root(cwd),
                      "title": name or title or "New session", "status": state, "model": model,
                      "contextTokens": context, "preview": preview,
                      "pid": pid, "memoryMB": tree_memory_mb(pid, procs),
                      "contextWindow": windows.get("claude-" + model) if model else None,
                      "updatedAt": o.get("statusUpdatedAt") or o.get("updatedAt") or started,
                      "startedAt": started})
    return found


# ---- pi: live processes matched to ~/.pi/agent/sessions/<cwd>/<ts>_<id>.jsonl ----

def is_pi(cmd):
    t = cmd.split()
    if not t:
        return False
    if os.path.basename(t[0]) == "pi":
        return True
    return (os.path.basename(t[0]) in ("node", "bun") and len(t) > 1
            and (os.path.basename(t[1]) == "pi" or "pi-coding-agent" in t[1]))


def text_of(message):
    content = message.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(c.get("text") or "" for c in content
                        if isinstance(c, dict) and c.get("type") == "text")
    return ""


def pi_read(path):
    title = name = last = last_ts = model = model_id = context = preview = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if o.get("type") == "session_info" and o.get("name"):
                name = o["name"]
            if o.get("type") == "model_change" and o.get("modelId"):
                model_id = o["modelId"]
                model = model_id.split("/")[-1]
            if o.get("type") != "message":
                continue
            m = o.get("message") or {}
            if m.get("role") == "system":
                continue
            if m.get("role") == "user" and title is None:
                title = " ".join(text_of(m).split())[:80] or None
            last, last_ts = m, o.get("timestamp")
            if m.get("role") == "assistant" and text_of(m).strip():
                preview = clip(text_of(m))
            u = m.get("usage") if m.get("role") == "assistant" else None
            if isinstance(u, dict):
                context = sum(u.get(k) or 0 for k in ("input", "output", "cacheRead", "cacheWrite")) or context
    # The turn is over once the assistant stops for any reason other than a tool call.
    done = last is None or (last.get("role") == "assistant"
                            and last.get("stopReason") not in ("toolUse", "tool_use"))
    return {"title": name or title, "status": "idle" if done else "busy", "ts": iso_ms(last_ts),
            "model": model, "context": context, "window": pi_windows().get(model_id),
            "preview": preview}


def pi_windows():
    # Custom providers declare their models, with context sizes, in models.json.
    found = {}
    try:
        with open(os.path.join(HOME, ".pi", "agent", "models.json")) as f:
            providers = json.load(f).get("providers") or {}
        for provider in providers.values():
            for m in provider.get("models") or []:
                if m.get("id") and m.get("contextWindow"):
                    found[m["id"]] = m["contextWindow"]
    except (OSError, ValueError, AttributeError):
        pass
    return found


def pi(procs):
    found = []
    live = sorted((p for p in procs.values() if is_pi(p["cmd"])), key=lambda p: -p["start"])
    if not live:
        return found
    files = []
    for path in glob.glob(os.path.join(HOME, ".pi", "agent", "sessions", "*", "*.jsonl")):
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                head = json.loads(f.readline())
            files.append({"path": path, "mtime": os.path.getmtime(path),
                          "cwd": head.get("cwd"), "id": head.get("id")})
        except (OSError, ValueError):
            continue
    files.sort(key=lambda f: -f["mtime"])
    claimed = set()
    for p in live:
        cwd = cwd_of(p["pid"])
        match = next((f for f in files if f["cwd"] == cwd and f["path"] not in claimed
                      and f["mtime"] >= p["start"] - 5), None)
        entry = {"kind": "pi", "id": "pid-%d" % p["pid"], "cwd": cwd, "project": project_root(cwd),
                 "title": "New session", "status": "idle",
                 "pid": p["pid"], "memoryMB": tree_memory_mb(p["pid"], procs),
                 "updatedAt": p["start"] * 1000, "startedAt": p["start"] * 1000}
        if match:
            claimed.add(match["path"])
            try:
                r = pi_read(match["path"])
            except OSError:
                r = {}
            entry.update({"id": match["id"] or entry["id"], "title": r.get("title") or "New session",
                          "status": r.get("status") or "idle", "model": r.get("model"),
                          "contextTokens": r.get("context"), "contextWindow": r.get("window"),
                          "preview": r.get("preview"),
                          "updatedAt": r.get("ts") or match["mtime"] * 1000})
        # pi writes nothing to the session file until a reply is complete, so the file
        # says "idle" all through generation. Its terminal UI is what gives it away:
        # 5-17% CPU while a turn runs, 0% at rest.
        if entry["status"] == "idle" and p["cpu"] >= 4.0:
            entry["status"] = "busy"
            entry["updatedAt"] = time.time() * 1000
        found.append(entry)
    return found


# ---- Hermes: its state dir belongs to another user, so only processes are visible ----

HERMES = re.compile(r"(^|[/\s])hermes(\s|$)|hermes-agent|hermes_cli")
NOT_HERMES = {"grep", "tail", "less", "cat", "vim", "nano", "ssh", "scp", "rsync", "git", "code"}


def hermes(procs):
    # This probe is launched with "hermes" as an argument; skip it and the shells above it.
    own, cur = set(), os.getpid()
    while cur in procs and cur not in own:
        own.add(cur)
        cur = procs[cur]["ppid"]
    own.add(os.getpid())
    mine = {}
    for pid, p in procs.items():
        first = os.path.basename(p["cmd"].split()[0]) if p["cmd"].split() else ""
        if pid not in own and first not in NOT_HERMES and HERMES.search(p["cmd"]):
            mine[pid] = p
    found = []
    for root in (p for p in mine.values() if p["ppid"] not in mine):
        tree, grew = {root["pid"]}, True
        while grew:
            grew = False
            for pid, p in mine.items():
                if pid not in tree and p["ppid"] in tree:
                    tree.add(pid)
                    grew = True
        text = " ".join(mine[pid]["cmd"] for pid in tree)
        gateway = re.search(r"hermes\s+gateway", text) is not None
        cwd = "" if gateway else cwd_of(root["pid"])
        found.append({"kind": "hermes", "id": "pid-%d" % root["pid"], "cwd": cwd,
                      "project": project_root(cwd) if cwd else "Hermes agent",
                      "title": "Gateway (messaging service)" if gateway else "Chat session",
                      "status": "running",
                      "updatedAt": root["start"] * 1000, "startedAt": root["start"] * 1000})
    return found


procs = processes()
sessions = []
# One agent's unreadable file must not hide the others.
for name, scan in (("claude", claude), ("pi", pi), ("hermes", hermes)):
    if name in WANT:
        try:
            sessions += scan(procs)
        except Exception as error:
            sys.stderr.write("%s scan failed: %r\n" % (name, error))
print(json.dumps({"sessions": sessions}))
"""#
}
