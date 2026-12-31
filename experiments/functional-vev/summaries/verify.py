"""Compare summaries and resumable scans in a pinned Vev task database."""

import argparse
import csv
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "908c1a34eb439fc5beeef6bca5896f7e98a60ce6"
TASKS = Path("experiments/functional/tasks")

sys.path.insert(0, str(HERE.parent))
from journal.verify import TRANSFORMED, unpack
from recovery.verify import check


def measure(work, env, cli):
    def run(*cmd):
        result = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True, timeout=300)
        if result.returncode or result.stderr:
            raise RuntimeError((cmd, result.stdout[-2000:], result.stderr[-2000:]))
        return result.stdout

    run(cli, "compile", TASKS / "summaries/bench/main.kvist", "--ownership-audit", "-o", "bench.odin")
    run("odin", "build", "bench.odin", "-file", "-o:speed", "-warnings-as-errors", "-out:bench")
    samples = {}
    for row in csv.DictReader(run(work / "bench").splitlines()):
        key = (int(row["width"]), int(row["queries"]), row["plan"], int(row["run"]))
        if key in samples:
            raise AssertionError(("duplicate result", key))
        samples[key] = (int(row["ns"]), int(row["peak_bytes"]), int(row["allocations"]))
    if len(samples) != 198:
        raise AssertionError(("unexpected sample count", len(samples)))
    print("width queries plan median_us max_peak_bytes max_allocations")
    for width in (1024, 16):
        for queries in (1, 8, 64):
            for trial in range(11):
                # Same keys, insertion order and destination type. A saved
                # projection should add no allocation or retained storage.
                counted = samples[width, queries, "counted", trial][1:]
                projected = samples[width, queries, "projected", trial][1:]
                if any(actual > base for actual, base in zip(projected, counted)):
                    raise AssertionError(("projection grew storage", width, queries, counted, projected))
            for plan in ("direct", "counted", "projected"):
                rows = [samples[width, queries, plan, i] for i in range(11)]
                ns, peaks, allocations = zip(*rows[1:])  # discard the warmup
                if plan != "direct" and (min(peaks) <= 0 or min(allocations) <= 0):
                    raise AssertionError("missing count table")
                print(width, queries, plan, f"{median(ns) / 1000:.1f}", max(peaks), max(allocations))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    parser.add_argument("--previous", action="store_true", help="repeat with Vev 5954b496")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-summary-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "KVIST_NO_COMPILE_CACHE"):
            env.pop(key, None)
        cli = args.compiler.resolve()
        unpack(work, env, args.vev, TRANSFORMED if args.previous else VEV)
        check(work, env, cli, TASKS / "main.kvist", "tasks", 13)
        destination = TASKS / "summaries"
        shutil.copytree(HERE, work / destination, ignore=shutil.ignore_patterns("*.py", "*.md", "__pycache__"))
        shutil.copytree(HERE.parents[1] / "collection-contracts/pipeline/groups", work / destination / "groups")
        shutil.copytree(HERE.parents[1] / "collection-contracts/keyed/fold", work / destination / "fold")
        check(work, env, cli, destination / "main.kvist", "summaries", 10)
        measure(work, env, cli)


if __name__ == "__main__":
    main()
