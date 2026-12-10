import Foundation

/// Reads CPU, GPU, memory and die temperature without root, on this Mac or over ssh.
/// CPU is reported as cumulative ticks; the caller turns two readings into a percentage.
enum Metrics {
    struct Reading: Decodable {
        let ticks: [UInt32]?    // user, system, idle, nice
        let gpu: Double?
        let temp: Double?
        let memUsed: Double?
        let memTotal: Double?
        let models: [LocalModel]?
        let memory: MemoryBreakdown?
        let pressure: String?
        let swapUsed: Double?
        let swapTotal: Double?
        let disk: DiskSpace?
        let battery: BatteryState?
        let uptime: Double?
        let processes: [ProcessGroup]?   // only when asked for
        let power: PowerReading?
        let agents: [String: [Double]]?   // agent -> [process count, summed cpu %]

        var status: MachineStatus {
            MachineStatus(memory: memory, pressure: pressure, swapUsed: swapUsed, swapTotal: swapTotal,
                          disk: disk, battery: battery, uptime: uptime)
        }
    }

    /// With `processes`, also lists the ten apps using the most memory (about a second of CPU).
    static func read(host: String?, processes: Bool = false) -> Reading? {
        let args = processes ? ["processes"] : []
        guard case .success(let data) = Remote.run(host: host, script: script, args: args) else { return nil }
        return try? JSONDecoder().decode(Reading.self, from: data)
    }

    static func cpuPercent(from old: [UInt32], to new: [UInt32]) -> Double? {
        guard old.count == 4, new.count == 4 else { return nil }
        // The counters are 32-bit and wrap; wrapping subtraction keeps the delta right.
        let d = zip(new, old).map { Double($0 &- $1) }
        let total = d.reduce(0, +)
        return total > 0 ? (total - d[2]) / total * 100 : nil
    }

    // Must stay compatible with the system Python (3.9).
    static let script = #"""
import ctypes, ctypes.util, json, os, plistlib, re, struct, subprocess, sys, time, urllib.request


def cpu_ticks():
    libc = ctypes.CDLL(ctypes.util.find_library("c"))
    libc.mach_host_self.restype = ctypes.c_uint
    info = (ctypes.c_uint * 4)()
    count = ctypes.c_uint(4)
    if libc.host_statistics(libc.mach_host_self(), 3, info, ctypes.byref(count)) != 0:
        return None
    return list(info)


def gpu_percent():
    out = subprocess.run(["/usr/sbin/ioreg", "-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"],
                         capture_output=True, text=True).stdout
    vals = [int(v) for v in re.findall(r'"Device Utilization %"=(\d+)', out)]
    return max(vals) if vals else None


GIB = 2.0 ** 30


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True, env={"LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}).stdout


def memory_breakdown(vm_stat, total):
    """Split `total` bytes of RAM the way Activity Monitor does, in GiB.

    app = anonymous - purgeable, cached = file-backed + purgeable, free = the rest.
    Counters from vm_stat do not add up exactly to the installed RAM; the segments
    are clamped so none is negative and together they equal `total`.
    """
    page = re.search(r"page size of (\d+)", vm_stat)
    if not page or not total or total <= 0:
        return None
    page = int(page.group(1))

    def pages(name):
        m = re.search(name + r":\s+(\d+)", vm_stat)
        return int(m.group(1)) if m else 0
    purgeable = pages("Pages purgeable")
    app = max(0, pages("Anonymous pages") - purgeable) * page
    wired = pages("Pages wired down") * page
    compressed = pages("Pages occupied by compressor") * page
    cached = (pages("File-backed pages") + purgeable) * page
    # Never report more than is installed: trim cached first, then app.
    excess = app + wired + compressed + cached - total
    if excess > 0:
        trim = min(cached, excess)
        cached -= trim
        excess -= trim
    if excess > 0:
        app = max(0, app - excess)
    free = max(0, total - app - wired - compressed - cached)
    parts = {"app": app, "wired": wired, "compressed": compressed, "cached": cached, "free": free}
    result = {k: v / GIB for k, v in parts.items()}
    result["total"] = total / GIB
    result["used"] = (app + wired + compressed) / GIB
    return result


def parse_swap(text):
    """'total = 10240.00M  used = 9000.19M  free = ...' -> (used, total) in GiB."""
    units = {"K": 2.0 ** 10, "M": 2.0 ** 20, "G": 2.0 ** 30}
    found = {}
    for key in ("total", "used"):
        m = re.search(key + r"\s*=\s*([0-9.]+)([KMG])", text or "")
        if not m:
            return None
        found[key] = float(m.group(1)) * units[m.group(2)] / GIB
    return found["used"], found["total"]


PRESSURE = {1: "normal", 2: "warning", 4: "critical"}


def parse_pressure(text):
    try:
        return PRESSURE.get(int((text or "").strip()))
    except ValueError:
        return None


def parse_battery(text):
    """pmset -g batt -> {"percent", "onBattery"}, or None when there is no battery."""
    m = re.search(r"InternalBattery[^\n]*?\t(\d+)%", text or "")
    if not m:
        return None
    return {"percent": int(m.group(1)), "onBattery": "'Battery Power'" in text}


def parse_uptime(boottime, now):
    """kern.boottime '{ sec = 1795343136, usec = ... }' -> seconds since boot."""
    m = re.search(r"sec\s*=\s*(\d+)", boottime or "")
    if not m:
        return None
    up = now - int(m.group(1))
    return up if up >= 0 else None


def disk(stat):
    """An os.statvfs result -> free and total in decimal GB, as Finder shows them."""
    if not stat or stat.f_blocks <= 0:
        return None
    return {"total": stat.f_blocks * stat.f_frsize / 1e9, "free": stat.f_bavail * stat.f_frsize / 1e9}


def parse_size(text):
    """A size as top prints it ('1777M', '29G', '376K', '1.2G+', '0B') -> bytes."""
    m = re.match(r"^([0-9]+(?:\.[0-9]+)?)([BKMGT])[+-]?$", (text or "").strip())
    if not m:
        return None
    return int(float(m.group(1)) * {"B": 1, "K": 2 ** 10, "M": 2 ** 20, "G": 2 ** 30, "T": 2 ** 40}[m.group(2)])


AI_LABELS = {"Claude Code", "Claude", "MLX server", "Ollama", "Hermes", "pi"}


def app_label(path, args):
    """The name a process is grouped under: its agent or model server, else its app bundle."""
    path, args = path or "", args or ""
    base = os.path.basename(path)
    if "mlx_lm" in args:
        return "MLX server"
    if base == "ollama" or "/Ollama.app/" in path:
        return "Ollama"
    if "hermes_cli" in args or "hermes-agent" in args:
        return "Hermes"
    if base == "pi" or "pi-coding-agent" in args:
        return "pi"
    if base == "claude":
        return "Claude Code"
    bundle = re.search(r"/([^/]+)\.app(/|$)", path)
    if bundle:
        return bundle.group(1)
    # A process that exited between the readings has neither; it is left out.
    return base or os.path.basename(args.split(" ")[0]) or None


def group_top(rows, n=10):
    """rows of (label, bytes) -> the n largest labels by summed memory, largest first."""
    totals, counts = {}, {}
    for label, size in rows:
        if label is None or size is None or size <= 0:
            continue
        totals[label] = totals.get(label, 0) + size
        counts[label] = counts.get(label, 0) + 1
    ranked = sorted(totals, key=lambda k: (-totals[k], k))[:max(0, n)]
    return [{"name": k, "memGB": totals[k] / GIB, "count": counts[k], "ai": k in AI_LABELS} for k in ranked]


def processes():
    # top reports every process's memory footprint without root; ps supplies the paths.
    out = run(["/usr/bin/top", "-l", "1", "-o", "mem", "-stats", "pid,mem"])
    sizes = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 2 and p[0].isdigit():
            sizes[int(p[0])] = parse_size(p[1])
    paths = {}
    for line in run(["/bin/ps", "-axwwo", "pid=,comm="]).splitlines():
        p = line.strip().split(None, 1)
        if len(p) == 2 and p[0].isdigit():
            paths[int(p[0])] = p[1]
    args = {}
    for line in run(["/bin/ps", "-axwwo", "pid=,args="]).splitlines():
        p = line.strip().split(None, 1)
        if len(p) == 2 and p[0].isdigit():
            args[int(p[0])] = p[1]
    return group_top([(app_label(paths.get(pid), args.get(pid)), size) for pid, size in sizes.items()])


def machine():
    total = int(run(["/usr/sbin/sysctl", "-n", "hw.memsize"]) or 0)
    swap = parse_swap(run(["/usr/sbin/sysctl", "-n", "vm.swapusage"]))
    stat = None
    for volume in ("/System/Volumes/Data", "/"):
        try:
            stat = os.statvfs(volume)
            break
        except OSError:
            continue
    return {
        "memory": memory_breakdown(run(["/usr/bin/vm_stat"]), total),
        "pressure": parse_pressure(run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"])),
        "swapUsed": swap[0] if swap else None,
        "swapTotal": swap[1] if swap else None,
        "disk": disk(stat),
        "battery": parse_battery(run(["/usr/bin/pmset", "-g", "batt"])),
        "uptime": parse_uptime(run(["/usr/sbin/sysctl", "-n", "kern.boottime"]), int(time.time())),
    }


def temperature():
    # Apple Silicon exposes its thermal sensors as HID services; no root needed.
    cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
    io = ctypes.CDLL(ctypes.util.find_library("IOKit"))
    vp, i64 = ctypes.c_void_p, ctypes.c_int64
    cf.CFStringCreateWithCString.restype = vp
    cf.CFStringCreateWithCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFNumberCreate.restype = vp
    cf.CFNumberCreate.argtypes = [vp, ctypes.c_long, vp]
    cf.CFDictionaryCreate.restype = vp
    cf.CFDictionaryCreate.argtypes = [vp, vp, vp, ctypes.c_long, vp, vp]
    cf.CFArrayGetCount.restype = ctypes.c_long
    cf.CFArrayGetCount.argtypes = [vp]
    cf.CFArrayGetValueAtIndex.restype = vp
    cf.CFArrayGetValueAtIndex.argtypes = [vp, ctypes.c_long]
    cf.CFStringGetCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
    io.IOHIDEventSystemClientCreate.restype = vp
    io.IOHIDEventSystemClientCreate.argtypes = [vp]
    io.IOHIDEventSystemClientSetMatching.argtypes = [vp, vp]
    io.IOHIDEventSystemClientCopyServices.restype = vp
    io.IOHIDEventSystemClientCopyServices.argtypes = [vp]
    io.IOHIDServiceClientCopyProperty.restype = vp
    io.IOHIDServiceClientCopyProperty.argtypes = [vp, vp]
    io.IOHIDServiceClientCopyEvent.restype = vp
    io.IOHIDServiceClientCopyEvent.argtypes = [vp, i64, ctypes.c_int32, i64]
    io.IOHIDEventGetFloatValue.restype = ctypes.c_double
    io.IOHIDEventGetFloatValue.argtypes = [vp, ctypes.c_int32]
    utf8 = 0x08000100

    def cfstr(text):
        return cf.CFStringCreateWithCString(None, text.encode(), utf8)

    def cfnum(value):
        v = ctypes.c_int32(value)
        return cf.CFNumberCreate(None, 3, ctypes.byref(v))

    keys = (vp * 2)(cfstr("PrimaryUsagePage"), cfstr("PrimaryUsage"))
    vals = (vp * 2)(cfnum(0xff00), cfnum(5))
    match = cf.CFDictionaryCreate(
        None, keys, vals, 2,
        ctypes.addressof(vp.in_dll(cf, "kCFTypeDictionaryKeyCallBacks")),
        ctypes.addressof(vp.in_dll(cf, "kCFTypeDictionaryValueCallBacks")))
    client = io.IOHIDEventSystemClientCreate(None)
    io.IOHIDEventSystemClientSetMatching(client, match)
    services = io.IOHIDEventSystemClientCopyServices(client)
    if not services:
        return None
    product = cfstr("Product")
    die, other = [], []
    for i in range(cf.CFArrayGetCount(services)):
        service = cf.CFArrayGetValueAtIndex(services, i)
        name = io.IOHIDServiceClientCopyProperty(service, product)
        event = io.IOHIDServiceClientCopyEvent(service, 15, 0, 0)
        if not name or not event:
            continue
        buf = ctypes.create_string_buffer(128)
        cf.CFStringGetCString(name, buf, 128, utf8)
        label = buf.value.decode(errors="replace")
        value = io.IOHIDEventGetFloatValue(event, 15 << 16)
        if not 0 < value < 130:
            continue
        if "tdie" in label:
            die.append(value)
        elif "tcal" not in label and "battery" not in label and "NAND" not in label:
            other.append(value)
    pool = die or other
    return round(max(pool), 1) if pool else None


def models():
    # MLX servers are plain processes; Ollama reports what it has loaded over HTTP.
    libc = ctypes.CDLL(ctypes.util.find_library("c"))
    out = subprocess.run(["ps", "-axwwo", "pid=,rss=,command="], capture_output=True, text=True).stdout
    found, ollama_up = [], False
    for line in out.splitlines():
        p = line.split(None, 2)
        if len(p) < 3:
            continue
        head = p[2].split()[:4]
        if any(t.endswith("/ollama") or t == "ollama" for t in head[:1]) and "serve" in head:
            ollama_up = True
        if any("mlx_lm.server" in t for t in head) or \
                (any("mlx_lm" in t for t in head) and "server" in head):
            model = re.search(r"--model\s+(\S+)", p[2])
            port = re.search(r"--port\s+(\d+)", p[2])
            buf = (ctypes.c_uint64 * 40)()
            # phys_footprint includes GPU-mapped weights; fall back to RSS for foreign processes.
            mem = buf[9] if libc.proc_pid_rusage(int(p[0]), 2, buf) == 0 and buf[9] else int(p[1]) * 1024
            found.append({"server": "MLX", "name": model.group(1).split("/")[-1] if model else "default model",
                          "memGB": mem / 2.0 ** 30, "port": int(port.group(1)) if port else None})
    if ollama_up:
        loaded = []
        try:
            with urllib.request.urlopen("http://127.0.0.1:11434/api/ps", timeout=1.5) as r:
                loaded = json.load(r).get("models") or []
        except Exception:
            pass
        for m in loaded:
            size = m.get("size_vram") or m.get("size")
            found.append({"server": "Ollama", "name": m.get("name"),
                          "memGB": size / 2.0 ** 30 if size else None, "port": 11434})
        if not loaded:
            found.append({"server": "Ollama", "name": None, "memGB": None, "port": 11434})
    return found

# --- Power ------------------------------------------------------------------------------------
# Three sources, none needing root except the last:
#  * the SMC's PSTR sensor: whole-system power in watts (laptops; some desktops read 0);
#  * IOReport's "Energy Model": cumulative CPU/GPU/ANE/DRAM energy, turned into watts by the
#    app from two readings (on some machines these counters never move without root);
#  * powermetrics, through `sudo -n`, only if a sudoers rule allows it without a password.

class _SMCVers(ctypes.Structure):
    _fields_ = [("major", ctypes.c_uint8), ("minor", ctypes.c_uint8), ("build", ctypes.c_uint8),
                ("reserved", ctypes.c_uint8), ("release", ctypes.c_uint16)]


class _SMCLimit(ctypes.Structure):
    _fields_ = [("version", ctypes.c_uint16), ("length", ctypes.c_uint16), ("cpu", ctypes.c_uint32),
                ("gpu", ctypes.c_uint32), ("mem", ctypes.c_uint32)]


class _SMCInfo(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint32), ("type", ctypes.c_uint32), ("attributes", ctypes.c_uint8)]


class _SMCData(ctypes.Structure):
    _fields_ = [("key", ctypes.c_uint32), ("vers", _SMCVers), ("limit", _SMCLimit), ("info", _SMCInfo),
                ("result", ctypes.c_uint8), ("status", ctypes.c_uint8), ("command", ctypes.c_uint8),
                ("data32", ctypes.c_uint32), ("bytes", ctypes.c_uint8 * 32)]


def smc_float(key):
    iokit = ctypes.CDLL("/System/Library/Frameworks/IOKit.framework/IOKit")
    system = ctypes.CDLL("/usr/lib/libSystem.dylib")
    iokit.IOServiceMatching.restype = ctypes.c_void_p
    iokit.IOServiceMatching.argtypes = [ctypes.c_char_p]
    iokit.IOServiceGetMatchingService.restype = ctypes.c_uint32
    iokit.IOServiceGetMatchingService.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
    iokit.IOServiceOpen.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32,
                                    ctypes.POINTER(ctypes.c_uint32)]
    iokit.IOServiceClose.argtypes = [ctypes.c_uint32]
    iokit.IOObjectRelease.argtypes = [ctypes.c_uint32]
    iokit.IOConnectCallStructMethod.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_size_t,
                                                ctypes.c_void_p, ctypes.POINTER(ctypes.c_size_t)]
    service = iokit.IOServiceGetMatchingService(0, iokit.IOServiceMatching(b"AppleSMC"))
    if not service:
        return None
    conn = ctypes.c_uint32()
    task = ctypes.c_uint32.in_dll(system, "mach_task_self_").value
    opened = iokit.IOServiceOpen(service, task, 0, ctypes.byref(conn))
    iokit.IOObjectRelease(service)
    if opened != 0:
        return None
    try:
        def call(request):
            reply, size = _SMCData(), ctypes.c_size_t(ctypes.sizeof(_SMCData))
            failed = iokit.IOConnectCallStructMethod(conn.value, 2, ctypes.byref(request), ctypes.sizeof(_SMCData),
                                                     ctypes.byref(reply), ctypes.byref(size))
            return None if failed or reply.result else reply
        request = _SMCData()
        request.key = int.from_bytes(key.encode(), "big")
        request.command = 9                                  # read key info
        info = call(request)
        if info is None or info.info.type != int.from_bytes(b"flt ", "big") or info.info.size != 4:
            return None
        request.info.size, request.command = 4, 5            # read bytes
        reply = call(request)
        return struct.unpack("<f", bytes(reply.bytes[:4]))[0] if reply else None
    finally:
        iokit.IOServiceClose(conn.value)


ENERGY_UNITS = {"mJ": 1e-3, "uJ": 1e-6, "nJ": 1e-9}


def energy_part(name):
    """Which part an IOReport Energy Model channel totals, or None for sub-channels."""
    if name == "GPU Energy":
        return "gpu"
    if name == "CPU Energy" or re.match(r"^DIE_\d+_CPU Energy$", name):
        return "cpu"
    if re.match(r"^ANE\d+(_\d+)?$", name):
        return "ane"
    if re.match(r"^DRAM\d+(_\d+)?$", name):
        return "dram"
    return None


def sum_energy(channels):
    """[(name, unit, value)] -> cumulative joules per part."""
    total = {}
    for name, unit, value in channels:
        part, scale = energy_part(name), ENERGY_UNITS.get(unit)
        if part and scale:
            total[part] = total.get(part, 0.0) + value * scale
    return total


def energy_channels():
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ior = ctypes.CDLL("/usr/lib/libIOReport.dylib")
    vp = ctypes.c_void_p
    cf.CFStringCreateWithCString.restype = vp
    cf.CFStringCreateWithCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFStringGetCString.argtypes = [vp, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
    cf.CFDictionaryGetValue.restype = vp
    cf.CFDictionaryGetValue.argtypes = [vp, vp]
    cf.CFArrayGetCount.restype = ctypes.c_long
    cf.CFArrayGetCount.argtypes = [vp]
    cf.CFArrayGetValueAtIndex.restype = vp
    cf.CFArrayGetValueAtIndex.argtypes = [vp, ctypes.c_long]
    cf.CFRelease.argtypes = [vp]
    ior.IOReportCopyChannelsInGroup.restype = vp
    ior.IOReportCopyChannelsInGroup.argtypes = [vp, vp, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_uint64]
    ior.IOReportCreateSubscription.restype = vp
    ior.IOReportCreateSubscription.argtypes = [vp, vp, ctypes.POINTER(vp), ctypes.c_uint64, vp]
    ior.IOReportCreateSamples.restype = vp
    ior.IOReportCreateSamples.argtypes = [vp, vp, vp]
    for name in ("IOReportChannelGetChannelName", "IOReportChannelGetUnitLabel"):
        getattr(ior, name).restype = vp
        getattr(ior, name).argtypes = [vp]
    ior.IOReportSimpleGetIntegerValue.restype = ctypes.c_int64
    ior.IOReportSimpleGetIntegerValue.argtypes = [vp, vp]
    utf8 = 0x08000100

    def cfstr(text):
        return cf.CFStringCreateWithCString(None, text.encode(), utf8)

    def pystr(ref):
        if not ref:
            return ""
        buf = ctypes.create_string_buffer(128)
        cf.CFStringGetCString(ref, buf, 128, utf8)
        return buf.value.decode()

    group, key = cfstr("Energy Model"), cfstr("IOReportChannels")
    wanted = ior.IOReportCopyChannelsInGroup(group, None, 0, 0, 0)
    if not wanted:
        return []
    subscribed = vp()
    subscription = ior.IOReportCreateSubscription(None, wanted, ctypes.byref(subscribed), 0, None)
    sample = ior.IOReportCreateSamples(subscription, subscribed, None) if subscription else None
    found = []
    if sample:
        channels = cf.CFDictionaryGetValue(sample, key)
        for i in range(cf.CFArrayGetCount(channels) if channels else 0):
            channel = cf.CFArrayGetValueAtIndex(channels, i)
            name = pystr(ior.IOReportChannelGetChannelName(channel))
            if energy_part(name):
                found.append((name, pystr(ior.IOReportChannelGetUnitLabel(channel)),
                              ior.IOReportSimpleGetIntegerValue(channel, None)))
    for ref in (sample, subscription, subscribed.value, wanted, group, key):
        if ref:
            cf.CFRelease(ref)
    return found


def parse_powermetrics(data):
    """powermetrics -f plist output -> watts per part (it reports milliwatts)."""
    info = plistlib.loads(data.rstrip(b"\0")).get("processor") or {}
    watts = {}
    for key, part in (("cpu_power", "cpu"), ("gpu_power", "gpu"), ("ane_power", "ane"), ("combined_power", "soc")):
        if isinstance(info.get(key), (int, float)):
            watts[part] = info[key] / 1000.0
    return watts or None


def powermetrics():
    # -n: never prompt. Without a sudoers rule for this exact command it fails at once.
    done = subprocess.run(["/usr/bin/sudo", "-n", "/usr/bin/powermetrics", "-n", "1", "-i", "500",
                           "--samplers", "cpu_power,gpu_power,ane_power", "-f", "plist"],
                          capture_output=True, timeout=10)
    return parse_powermetrics(done.stdout) if done.returncode == 0 and done.stdout else None


def power():
    total = safe(lambda: smc_float("PSTR"))
    result = {"total": total if total and total > 0 else None,
              "energy": safe(lambda: sum_energy(energy_channels())) or None}
    if result["total"] is None:
        result["watts"] = safe(powermetrics)
    return result


# --- Agents and the recorder ------------------------------------------------------------------

AGENT_LABELS = {"Claude Code": "claude", "pi": "pi", "Hermes": "hermes"}


def count_agents(rows):
    """rows of (label, %cpu) -> {agent: [process count, summed %cpu]} for the three agents."""
    found = {"claude": [0, 0.0], "pi": [0, 0.0], "hermes": [0, 0.0]}
    for label, cpu in rows:
        agent = AGENT_LABELS.get(label)
        if agent:
            found[agent][0] += 1
            found[agent][1] += cpu or 0.0
    return found


def agents():
    cpu, paths = {}, {}
    for line in run(["/bin/ps", "-axwwo", "pid=,%cpu=,comm="]).splitlines():
        p = line.strip().split(None, 2)
        if len(p) == 3 and p[0].isdigit():
            try:
                cpu[int(p[0])] = float(p[1])
            except ValueError:
                cpu[int(p[0])] = 0.0
            paths[int(p[0])] = p[2]
    rows = []
    for line in run(["/bin/ps", "-axwwo", "pid=,args="]).splitlines():
        p = line.strip().split(None, 1)
        if len(p) == 2 and p[0].isdigit() and int(p[0]) in paths:
            rows.append((app_label(paths[int(p[0])], p[1]), cpu[int(p[0])]))
    return count_agents(rows)


def cpu_percent(old, new):
    """Busy share between two (user, system, idle, nice) tick readings, in percent."""
    d = [(b - a) & 0xFFFFFFFF for a, b in zip(old, new)]
    return (sum(d) - d[2]) * 100.0 / sum(d) if sum(d) > 0 else None


def energy_watts(old, new, seconds):
    """Chip power (CPU + GPU + Neural Engine) from two energy readings, or None if they did not move."""
    if not old or not new or seconds <= 0:
        return None
    moved = [new[k] - old[k] for k in ("cpu", "gpu", "ane") if k in old and k in new and new[k] >= old[k]]
    return sum(moved) / seconds if any(m > 0 for m in moved) else None


def history_line(t, cpu, gpu, temp, mem, watts, chip, found):
    """One line of the history file. Columns, comma-separated, empty when unknown:
    time, cpu %, gpu %, temperature, memory GB, watts, 1 if watts is the chip only,
    then process count and summed cpu % for claude, pi and hermes."""
    def f(v):
        return "" if v is None else ("%.1f" % v)
    cells = ["%d" % t, f(cpu), f(gpu), f(temp), f(mem), f(watts), "1" if chip else "0"]
    for agent in ("claude", "pi", "hermes"):
        n, load = (found or {}).get(agent) or (0, 0.0)
        cells += ["%d" % n, "%.1f" % load]
    return ",".join(cells)


def record(path):
    """Appends one measurement to the history file. Meant to be run once a minute."""
    ticks, joules, start = safe(cpu_ticks), safe(lambda: sum_energy(energy_channels())), time.time()
    time.sleep(1)
    now = time.time()
    later, drawn = safe(cpu_ticks), safe(power) or {}
    cpu = cpu_percent(ticks, later) if ticks and later else None
    watts, chip = drawn.get("total"), False
    if watts is None:
        chip = True
        watts = (drawn.get("watts") or {}).get("soc")
        if watts is None:
            watts = energy_watts(joules, drawn.get("energy"), now - start)
    memory = (safe(machine) or {}).get("memory") or {}
    line = history_line(now, cpu, safe(gpu_percent), safe(temperature), memory.get("used"),
                        watts, chip and watts is not None, safe(agents))
    folder = os.path.dirname(path)
    if folder:
        os.makedirs(folder, exist_ok=True)
    with open(path, "a") as f:
        f.write(line + "\n")


def safe(fn):
    try:
        return fn()
    except Exception:
        return None


if __name__ == "__main__":
    if sys.argv[1:2] == ["record"]:
        record(sys.argv[2])
        sys.exit(0)
    status = safe(machine) or {}
    memory = status.get("memory") or {}
    output = {"ticks": safe(cpu_ticks), "gpu": safe(gpu_percent), "temp": safe(temperature),
              "memUsed": memory.get("used"), "memTotal": memory.get("total"), "models": safe(models), "power": safe(power),
              "agents": safe(agents)}
    output.update(status)
    # The process list costs about a second of CPU, so it is only read on request.
    if "processes" in sys.argv[1:]:
        output["processes"] = safe(processes)
    print(json.dumps(output))
"""#
}
