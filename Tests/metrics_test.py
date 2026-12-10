"""Tests for the machine-status script embedded in Sources/AIWatcher/Metrics.swift.

The script is the one the app actually ships: it is cut out of the Swift source and
loaded as a module, so these tests cannot drift from it. Run from the repo root:

    python3 -m unittest discover -s Tests -p '*_test.py'
"""
import json
import os
import pathlib
import subprocess
import sys
import time
import types
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT = ROOT / "Sources" / "AIWatcher" / "Metrics.swift"
GIB = 2 ** 30


def load_script():
    text = SWIFT.read_text()
    start = text.index('static let script = #"""') + len('static let script = #"""')
    end = text.rindex('"""#')
    return text[start:end]


SCRIPT = load_script()
m = types.ModuleType("metrics_script")
exec(compile(SCRIPT, str(SWIFT), "exec"), m.__dict__)  # __name__ is not "__main__": nothing runs


def vm_stat(page=16384, **pages):
    """A vm_stat report with the given page counts; unlisted counters are absent."""
    names = {
        "free": "Pages free", "wired": "Pages wired down", "purgeable": "Pages purgeable",
        "file": "File-backed pages", "anon": "Anonymous pages", "occupied": "Pages occupied by compressor",
    }
    lines = ["Mach Virtual Memory Statistics: (page size of %d bytes)" % page]
    lines += ["%s: %d." % (names[k], v) for k, v in pages.items()]
    return "\n".join(lines) + "\n"


class MemoryBreakdown(unittest.TestCase):
    def test_splits_like_activity_monitor(self):
        # Hand calculation with 1 GiB pages (page size 2**30) on a 16 GiB machine:
        # app = anon 5 - purgeable 1 = 4; wired 3; compressed 2; cached = file 4 + purgeable 1 = 5;
        # free = 16 - (4 + 3 + 2 + 5) = 2; used = 4 + 3 + 2 = 9.
        r = m.memory_breakdown(vm_stat(page=GIB, anon=5, purgeable=1, wired=3, occupied=2, file=4, free=99),
                               16 * GIB)
        self.assertEqual((r["app"], r["wired"], r["compressed"], r["cached"], r["free"]), (4, 3, 2, 5, 2))
        self.assertEqual(r["used"], 9)
        self.assertEqual(r["total"], 16)

    def test_trims_cached_when_counters_exceed_ram(self):
        # Studio-like overcount: 4 + 3 + 2 + 10 = 19 GiB of pages on a 16 GiB machine.
        # The 3 GiB excess comes out of cached (10 -> 7); free is 0, nothing negative.
        r = m.memory_breakdown(vm_stat(page=GIB, anon=4, wired=3, occupied=2, file=10), 16 * GIB)
        self.assertEqual((r["app"], r["wired"], r["compressed"], r["cached"], r["free"]), (4, 3, 2, 7, 0))

    def test_trims_app_once_cached_is_gone(self):
        # Excess 4 + 10 + 4 + 1 - 16 = 3 GiB; cached absorbs 1, app absorbs the remaining 2 (4 -> 2).
        r = m.memory_breakdown(vm_stat(page=GIB, anon=4, wired=10, occupied=4, file=1), 16 * GIB)
        self.assertEqual((r["app"], r["cached"], r["free"]), (2, 0, 0))
        self.assertEqual(r["app"] + r["wired"] + r["compressed"] + r["cached"] + r["free"], 16)

    def test_purgeable_larger_than_anonymous_does_not_go_negative(self):
        # anon 1 - purgeable 3 would be -2; app is floored at 0. cached = 0 + 3 = 3.
        r = m.memory_breakdown(vm_stat(page=GIB, anon=1, purgeable=3), 16 * GIB)
        self.assertEqual((r["app"], r["cached"], r["free"]), (0, 3, 13))

    def test_missing_page_size_or_total_gives_none(self):
        self.assertIsNone(m.memory_breakdown("no header here", 16 * GIB))
        self.assertIsNone(m.memory_breakdown(vm_stat(anon=1), 0))
        self.assertIsNone(m.memory_breakdown(vm_stat(anon=1), None))


class Swap(unittest.TestCase):
    def test_parses_megabytes(self):
        # sysctl vm.swapusage from the MacBook; 10240 MiB = 10 GiB, 9000.19 MiB = 8.7892... GiB.
        used, total = m.parse_swap("total = 10240.00M  used = 9000.19M  free = 1239.81M  (encrypted)")
        self.assertAlmostEqual(total, 10.0, places=9)
        self.assertAlmostEqual(used, 9000.19 / 1024, places=9)

    def test_parses_gigabytes(self):
        used, total = m.parse_swap("total = 2.00G  used = 0.50G  free = 1.50G")
        self.assertEqual((used, total), (0.5, 2.0))

    def test_garbage_gives_none(self):
        self.assertIsNone(m.parse_swap(""))
        self.assertIsNone(m.parse_swap("total = lots"))
        self.assertIsNone(m.parse_swap(None))


class Pressure(unittest.TestCase):
    def test_levels(self):
        # Values of kern.memorystatus_vm_pressure_level as documented by Apple's sysctl.
        self.assertEqual(m.parse_pressure("1\n"), "normal")
        self.assertEqual(m.parse_pressure("2"), "warning")
        self.assertEqual(m.parse_pressure("4"), "critical")

    def test_unknown_or_garbage(self):
        self.assertIsNone(m.parse_pressure("3"))
        self.assertIsNone(m.parse_pressure(""))
        self.assertIsNone(m.parse_pressure("high"))


class Battery(unittest.TestCase):
    def test_laptop_on_battery(self):
        # Verbatim pmset -g batt from the MacBook.
        text = ("Now drawing from 'Battery Power'\n"
                " -InternalBattery-0 (id=22216803)\t25%; discharging; 1:02 remaining present: true\n")
        self.assertEqual(m.parse_battery(text), {"percent": 25, "onBattery": True})

    def test_laptop_charging(self):
        text = ("Now drawing from 'AC Power'\n"
                " -InternalBattery-0 (id=22216803)\t100%; charged; 0:00 remaining present: true\n")
        self.assertEqual(m.parse_battery(text), {"percent": 100, "onBattery": False})

    def test_ups_is_not_the_machines_battery(self):
        # pmset also lists an attached UPS; a desktop on a UPS still has no battery of its own.
        text = ("Now drawing from 'AC Power'\n"
                " -UPS CP1500 (id=3)\t100%; charged; 0:00 remaining present: true\n")
        self.assertIsNone(m.parse_battery(text))

    def test_desktop_has_no_battery(self):
        # Verbatim from the Mac Studio.
        self.assertIsNone(m.parse_battery("Now drawing from 'AC Power'\n"))
        self.assertIsNone(m.parse_battery(""))


class Uptime(unittest.TestCase):
    def test_seconds_since_boot(self):
        # Booted at 1000, now 4600: up 3600 s.
        self.assertEqual(m.parse_uptime("{ sec = 1000, usec = 815278 } Sun Nov 22 11:25:36 2026", 4600), 3600)

    def test_boot_in_future_or_garbage(self):
        self.assertIsNone(m.parse_uptime("{ sec = 5000, usec = 0 }", 4600))
        self.assertIsNone(m.parse_uptime("", 4600))


class Disk(unittest.TestCase):
    def test_decimal_gigabytes(self):
        # 1,000,000 blocks of 4096 bytes = 4.096 GB total; 250,000 available = 1.024 GB.
        stat = types.SimpleNamespace(f_blocks=1_000_000, f_bavail=250_000, f_frsize=4096)
        self.assertEqual(m.disk(stat), {"total": 4.096, "free": 1.024})

    def test_empty_volume_or_missing(self):
        self.assertIsNone(m.disk(types.SimpleNamespace(f_blocks=0, f_bavail=0, f_frsize=4096)))
        self.assertIsNone(m.disk(None))


class Sizes(unittest.TestCase):
    def test_units(self):
        # Hand-converted: K, M, G, T are powers of 1024; top appends + or - for direction.
        self.assertEqual(m.parse_size("376K"), 376 * 1024)
        self.assertEqual(m.parse_size("1777M+"), 1777 * 2 ** 20)
        self.assertEqual(m.parse_size("29G"), 29 * 2 ** 30)
        self.assertEqual(m.parse_size("1.5G-"), 3 * 2 ** 29)
        self.assertEqual(m.parse_size("1T"), 2 ** 40)
        self.assertEqual(m.parse_size("0B"), 0)

    def test_garbage(self):
        for bad in ("", "MEM", "12", "12X", "-5M", None):
            self.assertIsNone(m.parse_size(bad), bad)


class Labels(unittest.TestCase):
    VSCODE_HELPER = ("/Applications/Visual Studio Code.app/Contents/Frameworks/"
                     "Code Helper (Renderer).app/Contents/MacOS/Code Helper (Renderer)")

    def test_helper_belongs_to_outermost_app(self):
        # Real paths from the MacBook: a helper inside a nested .app counts as its host app.
        self.assertEqual(m.app_label(self.VSCODE_HELPER, ""), "Visual Studio Code")
        self.assertEqual(m.app_label("/Applications/Arc.app/Contents/MacOS/Arc", ""), "Arc")

    def test_plain_executable_uses_its_name(self):
        self.assertEqual(m.app_label("/usr/libexec/logd", "/usr/libexec/logd"), "logd")
        self.assertEqual(m.app_label("/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
                                     ""), "WindowServer")

    def test_agents_and_model_servers(self):
        # Paths and arguments as seen on the two machines.
        self.assertEqual(m.app_label("/opt/homebrew/opt/python@3.14/bin/python3.14",
                                     "python3 /Users/x/.local/bin/mlx_lm.server --model m"), "MLX server")
        self.assertEqual(m.app_label("/opt/homebrew/opt/ollama/bin/ollama", "ollama serve"), "Ollama")
        self.assertEqual(m.app_label("/Applications/Ollama.app/Contents/Resources/ollama", "ollama serve"), "Ollama")
        self.assertEqual(m.app_label("/Users/agent/.hermes/tools/python3", "python3 -I -c import hermes_cli"),
                         "Hermes")
        self.assertEqual(m.app_label("/opt/homebrew/bin/pi", "pi"), "pi")
        self.assertEqual(m.app_label("/Users/x/.vscode/extensions/anthropic.claude-code-2.1.322/"
                                     "resources/native-binary/claude", "claude --output-format stream-json"),
                         "Claude Code")

    def test_agent_rule_wins_over_app_bundle(self):
        # A Python.app process that runs an MLX server is the MLX server, not "Python".
        self.assertEqual(m.app_label("/opt/homebrew/Frameworks/Python.framework/Resources/Python.app/"
                                     "Contents/MacOS/Python", "Python mlx_lm.server --port 8081"), "MLX server")

    def test_vanished_process(self):
        self.assertIsNone(m.app_label(None, None))
        self.assertIsNone(m.app_label("", ""))

    def test_name_containing_pi_is_not_pi(self):
        # Only the pi executable itself counts; "pip" and "spid" do not.
        self.assertEqual(m.app_label("/usr/bin/pip", "pip install x"), "pip")


class GroupTop(unittest.TestCase):
    def test_sums_and_ranks(self):
        # Code: 3 + 2 = 5 GiB over 2 processes; Ollama 4 GiB; Arc 1 GiB. Ranked 5, 4, 1.
        rows = [("Code", 3 * GIB), ("Ollama", 4 * GIB), ("Code", 2 * GIB), ("Arc", 1 * GIB)]
        self.assertEqual(m.group_top(rows), [
            {"name": "Code", "memGB": 5.0, "count": 2, "ai": False},
            {"name": "Ollama", "memGB": 4.0, "count": 1, "ai": True},
            {"name": "Arc", "memGB": 1.0, "count": 1, "ai": False},
        ])

    def test_keeps_only_n_largest(self):
        # 12 labels of sizes 1..12 GiB; n = 10 keeps 12 down to 3.
        rows = [("p%02d" % i, i * GIB) for i in range(1, 13)]
        top = m.group_top(rows, n=10)
        self.assertEqual([t["memGB"] for t in top], list(range(12, 2, -1)))

    def test_ties_break_by_name_so_order_is_stable(self):
        rows = [("b", GIB), ("a", GIB), ("c", GIB)]
        self.assertEqual([t["name"] for t in m.group_top(rows)], ["a", "b", "c"])
        self.assertEqual(m.group_top(rows), m.group_top(list(reversed(rows))))

    def test_drops_unreadable_and_vanished_rows(self):
        rows = [("a", None), ("b", 0), (None, GIB), ("c", 2 * GIB)]
        self.assertEqual([t["name"] for t in m.group_top(rows)], ["c"])

    def test_empty_and_zero(self):
        self.assertEqual(m.group_top([]), [])
        self.assertEqual(m.group_top([("a", GIB)], n=0), [])


class EndToEnd(unittest.TestCase):
    """Runs the script the way the app does, on this Mac. Values are live, so only
    relationships that must hold on any machine are checked."""

    @classmethod
    def setUpClass(cls):
        out = subprocess.run(["/usr/bin/python3", "-", "processes"], input=SCRIPT,
                             capture_output=True, text=True, timeout=60)
        cls.returncode, cls.stderr = out.returncode, out.stderr
        cls.data = json.loads(out.stdout) if out.returncode == 0 else {}

    def test_runs_cleanly_on_system_python(self):
        self.assertEqual(self.returncode, 0, self.stderr)

    def test_memory_segments_add_up_to_installed_ram(self):
        mem = self.data["memory"]
        parts = [mem[k] for k in ("app", "wired", "compressed", "cached", "free")]
        self.assertTrue(all(p >= 0 for p in parts), mem)
        self.assertAlmostEqual(sum(parts), mem["total"], places=6)
        # hw.memsize, read independently of the script.
        installed = int(subprocess.run(["/usr/sbin/sysctl", "-n", "hw.memsize"],
                                       capture_output=True, text=True).stdout)
        self.assertAlmostEqual(mem["total"], installed / GIB, places=6)
        self.assertEqual(self.data["memUsed"], mem["used"])

    def test_processes_ranked_and_capped(self):
        procs = self.data["processes"]
        self.assertTrue(1 <= len(procs) <= 10, procs)
        sizes = [p["memGB"] for p in procs]
        self.assertEqual(sizes, sorted(sizes, reverse=True))
        self.assertEqual(len({p["name"] for p in procs}), len(procs))

    def test_disk_matches_df(self):
        # df -k on the same volume is an independent reading; allow 1 GB for writes in between.
        disk = self.data["disk"]
        line = subprocess.run(["/bin/df", "-k", "/System/Volumes/Data"],
                              capture_output=True, text=True).stdout.splitlines()[1].split()
        self.assertAlmostEqual(disk["total"], int(line[1]) * 1024 / 1e9, delta=1)
        self.assertAlmostEqual(disk["free"], int(line[3]) * 1024 / 1e9, delta=1)

    def test_process_list_only_on_request(self):
        out = subprocess.run(["/usr/bin/python3", "-"], input=SCRIPT, capture_output=True, text=True, timeout=60)
        self.assertNotIn("processes", json.loads(out.stdout))


class EnergyChannels(unittest.TestCase):
    # Channel names as IOReport reports them on an M-series laptop (one die) and an Ultra (two).
    def test_totals_count_and_subchannels_do_not(self):
        self.assertEqual(m.energy_part("CPU Energy"), "cpu")
        self.assertEqual(m.energy_part("DIE_0_CPU Energy"), "cpu")
        self.assertEqual(m.energy_part("DIE_1_CPU Energy"), "cpu")
        self.assertEqual(m.energy_part("GPU Energy"), "gpu")
        self.assertEqual(m.energy_part("ANE0"), "ane")
        self.assertEqual(m.energy_part("ANE0_1"), "ane")
        self.assertEqual(m.energy_part("DRAM0"), "dram")
        self.assertEqual(m.energy_part("DRAM0_1"), "dram")
        # Parts of a total already counted, or other blocks: counting them would double up.
        for name in ("PACC0_CPU", "EACC_CPU", "PACC1_CPU3_SRAM", "GPU0", "GPU SRAM0", "DCS0", "AMCC0",
                     "DIE_0_MCPU0_0", "ECPUDTL00", "DISP0", "CPU Energy Extra"):
            self.assertIsNone(m.energy_part(name), name)

    def test_units_are_converted_to_joules_and_dies_summed(self):
        channels = [("DIE_0_CPU Energy", "mJ", 5000), ("DIE_1_CPU Energy", "mJ", 3000),
                    ("GPU Energy", "nJ", 2500000000), ("ANE0_0", "uJ", 400000), ("DRAM0", "mJ", 1500),
                    ("PACC0_CPU", "mJ", 999999), ("GPU Energy", "kJ", 7)]  # unknown unit: skipped
        totals = m.sum_energy(channels)
        # 5 + 3 J; 2.5e9 nJ = 2.5 J; 4e5 uJ = 0.4 J; 1500 mJ = 1.5 J.
        self.assertEqual(set(totals), {"cpu", "gpu", "ane", "dram"})
        self.assertAlmostEqual(totals["cpu"], 8.0)
        self.assertAlmostEqual(totals["gpu"], 2.5)
        self.assertAlmostEqual(totals["ane"], 0.4)
        self.assertAlmostEqual(totals["dram"], 1.5)

    def test_nothing_known_gives_nothing(self):
        self.assertEqual(m.sum_energy([]), {})
        self.assertEqual(m.sum_energy([("GPU0", "mJ", 5)]), {})


class PowerMetrics(unittest.TestCase):
    @staticmethod
    def plist(processor):
        import plistlib
        # powermetrics ends each sample with a NUL byte.
        return plistlib.dumps({"hw_model": "Mac16,9", "processor": processor}) + b"\0"

    def test_milliwatts_become_watts(self):
        data = self.plist({"cpu_power": 4250.0, "gpu_power": 18000.5, "ane_power": 0.0, "combined_power": 22250.5})
        self.assertEqual(m.parse_powermetrics(data), {"cpu": 4.25, "gpu": 18.0005, "ane": 0.0, "soc": 22.2505})

    def test_missing_figures_are_left_out(self):
        self.assertEqual(m.parse_powermetrics(self.plist({"cpu_power": 1000})), {"cpu": 1.0})
        self.assertIsNone(m.parse_powermetrics(self.plist({})))
        self.assertIsNone(m.parse_powermetrics(self.plist({"cpu_power": "n/a"})))

    def test_without_sudo_rights_it_fails_quietly(self):
        # Runs the real command. On a machine without the sudoers rule sudo -n refuses at once.
        if subprocess.run(["/usr/bin/sudo", "-n", "true"], capture_output=True).returncode == 0:
            self.skipTest("sudo works without a password here")
        self.assertIsNone(m.powermetrics())


class PowerEndToEnd(unittest.TestCase):
    def test_this_mac_reports_power(self):
        out = subprocess.run(["/usr/bin/python3", "-"], input=SCRIPT, capture_output=True, text=True, timeout=60)
        power = json.loads(out.stdout)["power"]
        energy = power["energy"]
        # Any running Apple Silicon Mac has spent energy in its CPU since boot.
        self.assertGreater(energy["cpu"], 0)
        if power["total"] is not None:
            # A laptop or desktop at rest or work draws more than 1 W and less than 400 W.
            self.assertGreater(power["total"], 1)
            self.assertLess(power["total"], 400)


class Recorder(unittest.TestCase):
    def test_agents_are_counted_with_their_cpu(self):
        rows = [("Claude Code", 1.5), ("Claude Code", 0.5), ("pi", 12.0), ("Hermes", 0.0),
                ("Ollama", 80.0), ("Visual Studio Code", 30.0), (None, 5.0)]
        self.assertEqual(m.count_agents(rows), {"claude": [2, 2.0], "pi": [1, 12.0], "hermes": [1, 0.0]})
        self.assertEqual(m.count_agents([]), {"claude": [0, 0.0], "pi": [0, 0.0], "hermes": [0, 0.0]})

    def test_cpu_percent_between_two_tick_readings(self):
        # 30 user + 10 system + 60 idle ticks passed: 40% busy.
        self.assertAlmostEqual(m.cpu_percent([100, 50, 1000, 0], [130, 60, 1060, 0]), 40.0)
        self.assertIsNone(m.cpu_percent([1, 1, 1, 1], [1, 1, 1, 1]))
        # The 32-bit counters wrap: 4294967290 -> 4 is 10 ticks, with 10 idle: 50%.
        self.assertAlmostEqual(m.cpu_percent([4294967290, 0, 0, 0], [4, 0, 10, 0]), 50.0)

    def test_chip_watts_from_energy(self):
        # 6 J CPU + 3 J GPU + 1 J ANE over 2 s is 5 W. DRAM is not part of the chip figure.
        old = {"cpu": 100.0, "gpu": 10.0, "ane": 1.0, "dram": 50.0}
        new = {"cpu": 106.0, "gpu": 13.0, "ane": 2.0, "dram": 90.0}
        self.assertAlmostEqual(m.energy_watts(old, new, 2), 5.0)
        self.assertIsNone(m.energy_watts(old, old, 2))      # frozen counters are not 0 W
        self.assertIsNone(m.energy_watts(None, new, 2))
        self.assertIsNone(m.energy_watts(old, new, 0))

    def test_history_line_format(self):
        line = m.history_line(1796933128.7, 1.54, 0.0, 24.86, 36.71, 0.34, True,
                              {"claude": [0, 0.0], "pi": [2, 7.25], "hermes": [3, 0.0]})
        self.assertEqual(line, "1796933128,1.5,0.0,24.9,36.7,0.3,1,0,0.0,2,7.2,3,0.0")
        # Unknown values stay empty, so they are not read as zero.
        self.assertEqual(m.history_line(60, None, None, None, None, None, False, None),
                         "60,,,,,,0,0,0.0,0,0.0,0,0.0")

    def test_record_appends_one_line_per_run(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "new", "history.csv")
            for _ in range(2):
                subprocess.run(["/usr/bin/python3", "-", "record", path], input=SCRIPT, text=True,
                               check=True, timeout=60)
            lines = open(path).read().splitlines()
        self.assertEqual(len(lines), 2)
        for line in lines:
            cells = line.split(",")
            self.assertEqual(len(cells), 13)
            self.assertLess(abs(int(cells[0]) - time.time()), 120)
            self.assertTrue(0 <= float(cells[1]) <= 100)        # CPU percent
            self.assertGreater(float(cells[4]), 1)              # GB of memory in use


if __name__ == "__main__":
    unittest.main()
