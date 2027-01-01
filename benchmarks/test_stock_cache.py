"""Cache harness tests with a stand-in for the stock CLI; no upstream build and no timings."""
import contextlib
import functools
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

import large_workload
import stock_cache
from stock_cache import (KernelWorkload, LargeWorkload, cache_event, logged_event, object_cache, run_sequence,
                         self_test_result)
from stock_tiers import Recorder

# A content-addressed cache like upstream's. The mode breaks one property at a time.
FAKE_CLI = r'''
import hashlib, os, pathlib, sys
sys.path.insert(0, sys.argv[1])
import large_workload, stock_tiers
mode, source = sys.argv[2], pathlib.Path(sys.argv[3])
files = sorted(source.parent.glob("*.das"))
key = hashlib.sha256(b"".join(f.read_bytes() for f in files)).hexdigest()[:16]
if mode == "stale":
    key = "stale"
cache = pathlib.Path(".cache/daslang/_anon_1")
cache.mkdir(parents=True, exist_ok=True)
dll = cache / (key + ".dll")
hit = dll.exists() and mode != "rebuild"
if mode == "evict" and not hit:
    for old in cache.glob("*.dll"):
        old.unlink()
if not hit and mode != "no-cache":
    dll.unlink(missing_ok=True)
    dll.write_text("\n".join(f.read_text() for f in files))
code = dll.read_text() if dll.exists() else files[0].read_text()
if os.environ.get("DAS_LOG_LEVEL") == "info":
    shown = not hit if mode == "wrong-log" else hit
    print("LLVM JIT: DLL cache " + ("hit " if shown else "miss, codegen for ") + str(dll))
print("ZDAS_TIER|true|true")
if "run_benchmark" in code:
    seed = stock_tiers.SEED + ("run_benchmark(%du" % (stock_tiers.SEED + 1) in code)
    for kind, r in stock_tiers.EXPECTED:
        print("ZDAS_BENCH|%s|%d|%d|%d" % (kind, r, r + 1, stock_tiers.oracle(kind, r, seed)))
else:
    edited = large_workload.sources(True)["zdas_large_m7.das"] in code
    for (module, batch), value in large_workload.expected(edited).items():
        print("ZDAS_LARGE|%d|%d|%d|%#x" % (module, batch, batch + 1, value))
'''


class SequenceTest(unittest.TestCase):
    def sequence(self, mode, workload=None, logged=False):
        with tempfile.TemporaryDirectory() as temporary:
            out = Path(temporary)
            (out / "cli.py").write_text(FAKE_CLI)
            recorder = Recorder(out, {}, {"runs": []})
            with contextlib.redirect_stdout(io.StringIO()):
                run_sequence(recorder, "0-test", workload or LargeWorkload(),
                             lambda source: [sys.executable, out / "cli.py", stock_cache.HERE, mode, source], logged)
            return recorder.report["runs"]

    def test_both_workloads_prove_every_step(self):
        for workload in (KernelWorkload(), LargeWorkload()):
            rows = self.sequence("good", workload, logged=True)
            self.assertEqual([row["cache"]["event"] for row in rows], ["miss", "hit", "miss", "hit", "hit"])
            self.assertNotEqual(rows[0]["cache"]["written"], rows[2]["cache"]["written"])
            self.assertEqual(rows[4]["samples"], rows[0]["samples"])

    def test_stale_code_after_an_edit_is_refused(self):
        for workload in (KernelWorkload(), LargeWorkload()):
            with self.assertRaisesRegex(ValueError, "checksum"):
                self.sequence("stale", workload)

    def test_warm_start_that_writes_the_dll_again_is_refused(self):
        with self.assertRaisesRegex(ValueError, "cannot tell hit from miss"):
            self.sequence("rebuild")

    def test_run_without_a_cache_is_refused(self):
        with self.assertRaisesRegex(ValueError, "cannot tell hit from miss"):
            self.sequence("no-cache")

    def test_edit_that_drops_the_first_dll_is_refused(self):
        with self.assertRaisesRegex(ValueError, "cannot tell hit from miss"):
            self.sequence("evict")

    def test_log_that_contradicts_the_files_is_refused(self):
        with self.assertRaisesRegex(RuntimeError, "logged a hit"):
            self.sequence("wrong-log", logged=True)


class MainTest(unittest.TestCase):
    """The whole driver, with the stand-in behind the stock command line."""

    LAUNCHER = """#!{python}
import pathlib, subprocess, sys
arguments = sys.argv[1:]
if any(a.endswith("dastest.das") for a in arguments):
    print("--- FAIL 'test_x' 1ms\\n2 tests, 1 passed, 1 failed, 0 errors, 0 skipped")
    sys.exit(1)
source = next(a for a in arguments if a.endswith(".das"))
mode = "good" if "-jit" in arguments and "-jit-no-cache" not in arguments else "no-cache"
text = subprocess.check_output([sys.executable, {cli!r}, {here!r}, mode, source], text=True)
print(text if "-jit" in arguments else text.replace("true|true", "false|false"))
"""

    def test_report(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            (root / "cli.py").write_text(FAKE_CLI)
            launcher = root / "daslang"
            launcher.write_text(self.LAUNCHER.format(python=sys.executable, cli=str(root / "cli.py"),
                                                     here=str(stock_cache.HERE)))
            launcher.chmod(0o755)
            (root / "upstream/tests/one").mkdir(parents=True)
            (root / "CMakeCache.txt").write_text("")
            arguments = ["stock_cache.py", "--upstream", str(root / "upstream"), "--build", str(root),
                         "--out", str(root / "out"), "--trials", "1", "--self-test", "tests/one"]
            with mock.patch.object(stock_cache, "checked_cli", return_value=launcher), \
                    mock.patch.object(stock_cache, "WORKLOADS", (LargeWorkload(),)), \
                    mock.patch.object(sys, "argv", arguments), contextlib.redirect_stdout(io.StringIO()):
                stock_cache.main()
            report = json.loads((root / "out/report.json").read_text())
        self.assertTrue(report["complete"])
        lanes = {f"large-{policy}-{step}" for policy in ("dll", "dll-ast")
                 for step in ("cold", "warm", "edit", "edit-warm", "revert")}
        self.assertEqual(set(report["summary"]), lanes | {"large-jit-memory", "large-interp"})
        self.assertEqual([(r["tier"], r["exit"], r["failed_tests"]) for r in report["self_tests"]],
                         [("interp", 1, ["test_x"]), ("jit", 1, ["test_x"])])


class EventTest(unittest.TestCase):
    def test_cache_event(self):
        one, two = {"a.dll": ("1", 1)}, {"a.dll": ("1", 1), "b.dll": ("2", 2)}
        self.assertEqual(cache_event({}, one), ("miss", "a.dll"))
        self.assertEqual(cache_event(one, two), ("miss", "b.dll"))
        self.assertEqual(cache_event(two, two), ("hit", None))
        for before, after in (({}, {}), ({}, two), (one, {"a.dll": ("1", 9)}), (one, {"b.dll": ("2", 2)})):
            with self.assertRaises(ValueError):
                cache_event(before, after)

    def test_upstream_log_lines(self):
        self.assertEqual(logged_event("x\nLLVM JIT: DLL cache hit .cache/daslang/_anon_12/0xab.dll\n"), ("hit", "0xab"))
        self.assertEqual(logged_event("LLVM JIT: DLL cache miss, codegen for .cache/daslang/_anon_12/0xab.dll"),
                         ("miss", "0xab"))
        with self.assertRaises(ValueError):
            logged_event("LLVM JIT: 4 functions in 0.1 sec (codegen, O3)")

    def test_object_cache(self):
        self.assertEqual(object_cache("LLVM JIT: obj cache - 8/9 partitions cached\n"), {"cached": 8, "partitions": 9})
        self.assertIsNone(object_cache("LLVM JIT: obj cache off - all 9 partitions re-emit"))

    def test_self_test_failures_are_listed(self):
        text = "\x1b[31m  --- FAIL 'test_b' 1ms\x1b[0m\n--- PASS 'test_c' 1ms\n--- FAIL 'test_a' 2ms\n" \
               "3 tests, 1 passed, 2 failed, 0 errors, 0 skipped\n"
        result = self_test_result(text, {"exit": 1, "timeout": False})
        self.assertEqual(result["failed_tests"], ["test_a", "test_b"])
        self.assertEqual(result["counts"], {"total": 3, "passed": 1, "failed": 2, "errors": 0, "skipped": 0})
        self.assertIsNone(self_test_result("crash", {"exit": -11, "timeout": False})["counts"])


class LargeWorkloadTest(unittest.TestCase):
    def rows(self, edit=False):
        return "ZDAS_TIER|true|true\n" + "\n".join(
            f"ZDAS_LARGE|{m}|{b}|{b + 1}|{value:#x}" for (m, b), value in large_workload.expected(edit).items())

    def test_size_and_shape(self):
        files = large_workload.sources()
        self.assertEqual(len(files), large_workload.MODULES + 1)
        text = "".join(files.values())
        self.assertEqual(text.count("def public m"), large_workload.MODULES * (large_workload.FUNCTIONS + 1))
        self.assertGreater(text.count("\n"), 3000)

    def test_edit_changes_one_module_and_its_checksums(self):
        before, after = large_workload.sources(), large_workload.sources(True)
        self.assertEqual([name for name in before if before[name] != after[name]], ["zdas_large_m7.das"])
        plain, edited = large_workload.expected(), large_workload.expected(True)
        self.assertEqual({m for m, b in plain if plain[m, b] != edited[m, b]}, {large_workload.MODULES - 1})

    def test_validate(self):
        check = functools.partial(large_workload.validate, required_tier="ZDAS_TIER|true|true")
        self.assertEqual(check(self.rows())["warm_median_ns"], 3 * large_workload.MODULES)
        check(self.rows(True), edit=True)
        bad = (self.rows(True), self.rows().rsplit("\n", 1)[0], self.rows() + "\n" + self.rows().rsplit("\n", 1)[1],
               self.rows().replace("|0|0|1|", "|0|0|x|"), self.rows().replace("true|true", "true|false"))
        for text in bad:
            with self.assertRaises(ValueError):
                check(text)


if __name__ == "__main__":
    unittest.main()
