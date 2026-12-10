"""Tests for the token history scanner embedded in Sources/AIWatcher/UsageHistory.swift.

Run with:  python3 -m unittest discover -s Tests -p '*_test.py'
"""
import json
import os
import pathlib
import tempfile
import types
import unittest

SWIFT = pathlib.Path(__file__).resolve().parent.parent / "Sources" / "AIWatcher" / "UsageHistory.swift"
text = SWIFT.read_text()
SCRIPT = text[text.index('static let script = #"""') + len('static let script = #"""'):text.rindex('"""#')]
u = types.ModuleType("usage_script")
exec(compile(SCRIPT, str(SWIFT), "exec"), u.__dict__)

# 2026-12-08 19:00:00 UTC, worked out by hand: 20795 days after 1970-01-01, plus 19 hours.
H19 = 20795 * 86400 + 19 * 3600


def claude_line(mid, stamp, model="claude-opus-5-5", **usage):
    return {"type": "assistant", "timestamp": stamp, "cwd": "/Users/x/Apps/AI-watcher",
            "message": {"id": mid, "model": model, "usage": usage}}


class Hours(unittest.TestCase):
    def test_timestamp_to_start_of_hour(self):
        self.assertEqual(u.hour_of("2026-12-08T19:52:46.921Z"), H19)
        self.assertEqual(u.hour_of("2026-12-08T19:00:00Z"), H19)
        self.assertEqual(u.hour_of("2026-12-08T20:00:00Z"), H19 + 3600)

    def test_bad_timestamps(self):
        for bad in (None, 1796759566077, "", "yesterday", "2026-13-40T99:00:00Z"):
            self.assertIsNone(u.hour_of(bad), bad)


class Entries(unittest.TestCase):
    def test_claude_reply(self):
        line = claude_line("msg_1", "2026-12-08T19:52:46.921Z", input_tokens=10, output_tokens=20,
                           cache_read_input_tokens=300, cache_creation_input_tokens=4)
        # Order: input, output, cache read, cache write.
        self.assertEqual(u.claude_entry(line), ("msg_1", H19, "claude-opus-5-5", [10, 20, 300, 4]))

    def test_claude_lines_that_are_not_replies(self):
        self.assertIsNone(u.claude_entry({"type": "user", "message": {"id": "a", "usage": {}}}))
        self.assertIsNone(u.claude_entry({"type": "assistant", "timestamp": "2026-12-08T19:00:00Z"}))
        self.assertIsNone(u.claude_entry(claude_line("", "2026-12-08T19:00:00Z", input_tokens=1)))
        self.assertIsNone(u.claude_entry(claude_line("m", "garbage", input_tokens=1)))

    def test_odd_token_values_count_as_zero(self):
        line = claude_line("m", "2026-12-08T19:00:00Z", input_tokens="12", output_tokens=-5,
                           cache_read_input_tokens=None, cache_creation_input_tokens=True)
        self.assertEqual(u.claude_entry(line)[3], [0, 0, 0, 0])

    def test_pi_reply(self):
        line = {"type": "message", "id": "cf94de53", "timestamp": "2026-12-08T19:52:46.921Z",
                "message": {"role": "assistant", "model": "inkling-128k",
                            "usage": {"input": 1657, "output": 66, "cacheRead": 5, "cacheWrite": 7, "totalTokens": 1723}}}
        self.assertEqual(u.pi_entry(line), ("cf94de53", H19, "inkling-128k", [1657, 66, 5, 7]))
        line["message"]["role"] = "user"
        self.assertIsNone(u.pi_entry(line))


class Rows(unittest.TestCase):
    def test_sums_per_hour_and_model(self):
        found = {"a": (H19, "opus", [1, 2, 3, 4]), "b": (H19, "opus", [10, 20, 30, 40]),
                 "c": (H19, "haiku", [5, 0, 0, 0]), "d": (H19 + 3600, "opus", [7, 0, 0, 0])}
        self.assertEqual(u.rows_of(found), [[H19, "haiku", 5, 0, 0, 0, 1], [H19, "opus", 11, 22, 33, 44, 2],
                                            [H19 + 3600, "opus", 7, 0, 0, 0, 1]])
        self.assertEqual(u.rows_of({}), [])


class Scan(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, "projects")
        os.makedirs(os.path.join(self.root, "-Users-x-Apps-AI-watcher", "s1", "subagents"))
        self.sources = (("claude", self.root, u.claude_entry, b'"usage"'),)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, lines):
        path = os.path.join(self.root, rel)
        with open(path, "w") as f:
            for line in lines:
                f.write((line if isinstance(line, str) else json.dumps(line)) + "\n")
        return path

    def test_a_reply_logged_twice_counts_once_and_bad_lines_are_skipped(self):
        # Claude Code logs a reply once per content block; the last line has the final counts.
        self.write("-Users-x-Apps-AI-watcher/s1.jsonl", [
            {"type": "user", "cwd": "/Users/x/Apps/AI-watcher", "message": {"role": "user"}},
            claude_line("m1", "2026-12-08T19:10:00Z", input_tokens=5, output_tokens=1),
            claude_line("m1", "2026-12-08T19:10:02Z", input_tokens=5, output_tokens=50),
            '{"type":"assistant","usage" broken json',
            claude_line("m2", "2026-12-08T20:30:00Z", input_tokens=7, output_tokens=3),
        ])
        files = u.scan(0, self.sources)
        self.assertEqual(files, [{"id": "-Users-x-Apps-AI-watcher/s1.jsonl", "agent": "claude",
                                  "project": "AI-watcher",
                                  "rows": [[H19, "claude-opus-5-5", 5, 50, 0, 0, 1],
                                           [H19 + 3600, "claude-opus-5-5", 7, 3, 0, 0, 1]]}])

    def test_only_files_changed_since_are_scanned_and_empty_ones_left_out(self):
        old = self.write("-Users-x-Apps-AI-watcher/old.jsonl", [claude_line("m", "2026-12-08T19:00:00Z", input_tokens=1)])
        new = self.write("-Users-x-Apps-AI-watcher/s1/subagents/new.jsonl",
                         [claude_line("n", "2026-12-08T19:00:00Z", input_tokens=2)])
        self.write("-Users-x-Apps-AI-watcher/empty.jsonl", [{"type": "user"}])
        self.write("-Users-x-Apps-AI-watcher/notes.txt", [claude_line("t", "2026-12-08T19:00:00Z", input_tokens=9)])
        os.utime(old, (1000, 1000))
        os.utime(new, (3000, 3000))
        self.assertEqual([f["id"] for f in u.scan(2000, self.sources)],
                         ["-Users-x-Apps-AI-watcher/s1/subagents/new.jsonl"])
        self.assertEqual(len(u.scan(0, self.sources)), 2)

    def test_a_missing_folder_is_no_error(self):
        self.assertEqual(u.scan(0, (("pi", os.path.join(self.tmp.name, "nope"), u.pi_entry, b'"usage"'),)), [])


if __name__ == "__main__":
    unittest.main()
