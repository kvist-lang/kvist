"""Measure application and adapter edits against a wrapped, caller-backed window."""

import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ADAPTER = """(package history)
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(import w "../window")

(defn sample [xs: w.Window, i: int] -> int
  (w.at xs {index}))

(extend-type w.Window
  coll.Counted (count w.size)
  coll.Indexed (nth sample))
"""
CLIENT = """(package main)
(import w "window")
(import h "history")
(defn main []
  (let [storage (zero [3]int)
        xs (w.create storage[:])]
    (for [x ([]int [10 20 30 40])] (w.push! (addr xs) x))
    (println {expression})))
"""


def trial(compiler, work, env):
    shutil.copytree(HERE / "rolling/window", work / "window")
    adapter = work / "history/history.kvist"
    adapter.parent.mkdir()
    main = work / "main.kvist"
    timing = work / "time.json"
    binary = work / "program"
    env = dict(env, KVIST_CACHE_DIR=str(work / "cache"))
    adapter.write_text(ADAPTER.format(index="i"))
    # A fixed-size window drops 10. Both directions keep the same public
    # signatures, and the consuming program is untouched during the adapter edit.
    for change, expression, index, expected in [
        ("cold", "(count xs)", None, 3),
        ("add-nth", "(nth xs 0)", None, 20),
        ("last", "(nth xs (- (count xs) 1))", None, 40),
        ("reverse", None, "(- (- (w.size xs) 1) i)", 20),
        ("first", "(nth xs 0)", None, 40),
        ("hit", None, None, 40),
    ]:
        if expression is not None:
            main.write_text(CLIENT.format(expression=expression))
        if index is not None:
            adapter.write_text(ADAPTER.format(index=index))
        binary.unlink(missing_ok=True)
        subprocess.run([compiler, "build", main, "--out", binary, "--timings-json", timing],
                       cwd=work, env=env, check=True)
        result = subprocess.check_output([binary], cwd=work, env=env).strip()
        if result != str(expected).encode():
            raise RuntimeError(f"{change} expected {expected}, got {result!r}")
        report = json.loads(timing.read_text())
        if report["cache_status"] != ("hit" if change == "hit" else "miss"):
            raise RuntimeError(f"{change} unexpected cache status {report['cache_status']}")
        if report["imports_reused"] != (change in ("last", "first")):
            raise RuntimeError(f"{change} unexpected import reuse {report['imports_reused']}")
        yield change, (report["packages_reused"], report["packages_emitted"],
                       report["frontend_ms"], report["total_ms"])


def benchmark(work, samples):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    compiler = work / "kvist"
    subprocess.run(["odin", "build", "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true",
                    "-out:" + str(compiler)], cwd=ROOT, env=env, check=True)
    rows = defaultdict(list)
    for i in range(samples):
        for change, row in trial(compiler, work / str(i), env):
            rows[change].append(row)
    print(f"Median of {samples} builds per step")
    print("step reused emitted frontend_ms total_ms")
    for change, values in rows.items():
        reused, emitted, frontend, total = map(median, zip(*values))
        print(change, f"{reused:g} {emitted:g} {frontend:.2f} {total:.2f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory() as directory:
        benchmark(Path(directory), args.samples)
