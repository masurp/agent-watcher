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
    }

    static func read(host: String?) -> Reading? {
        guard case .success(let data) = Remote.run(host: host, script: script) else { return nil }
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
import ctypes, ctypes.util, json, re, subprocess, urllib.request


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


def memory():
    total = int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.memsize"],
                               capture_output=True, text=True).stdout)
    out = subprocess.run(["/usr/bin/vm_stat"], capture_output=True, text=True).stdout
    page = int(re.search(r"page size of (\d+)", out).group(1))

    def pages(name):
        m = re.search(name + r":\s+(\d+)", out)
        return int(m.group(1)) if m else 0
    used = pages("Pages active") + pages("Pages wired down") + pages("Pages occupied by compressor")
    return used * page / 2.0 ** 30, total / 2.0 ** 30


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


def safe(fn):
    try:
        return fn()
    except Exception:
        return None


mem = safe(memory) or (None, None)
print(json.dumps({"ticks": safe(cpu_ticks), "gpu": safe(gpu_percent), "temp": safe(temperature),
                  "memUsed": mem[0], "memTotal": mem[1], "models": safe(models)}))
"""#
}
