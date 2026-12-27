"""Measure an entry edit and checked, distinct evaluations in a typed encoder session."""

import argparse
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ENTRY = '''(package main)
(import json "json")
(import m "model")
(import edn "kvist:edn")
(json.defencoder show m.User)
(defn main [] (edn.prn (show (m.User NUMBER "Ada"))))
'''


def measure(work, compiler, cache, samples):
    env = dict(os.environ, KVIST_ROOT=str(HERE.parents[1] / "src/kvist"),
               KVIST_CACHE_DIR=str(cache), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    entry = work / "main.kvist"

    def run(*args, stdin=None):
        return subprocess.run([compiler, *args], cwd=work, env=env, text=True, input=stdin,
                              stdout=subprocess.PIPE, timeout=180, check=True).stdout

    checks = []
    for number in (7, 8):
        entry.write_text(ENTRY.replace("NUMBER", str(number)))
        report = work / f"{number}.json"
        run("frontend-check", entry, "--timings-json", report)
        data = json.loads(report.read_text())
        if not data["success"] or data["imports_reused"] != (number == 8) or data["cache_status"] != "miss":
            raise RuntimeError(f"unexpected cache behavior for entry {number}: {data}")
        checks.append({key: data[key] for key in ("total_ms", "packages_reused", "imports_reused")})
    snapshot, = cache.rglob("imports-*.bin")
    size = snapshot.stat().st_size

    numbers = range(10, 11 + samples)
    requests = [dict(id=str(n), op="eval", source=f'(edn.prn (show (m.User {n} "Ada")))') for n in numbers]
    requests.append(dict(id="close", op="close"))
    raw = run("repl", entry, "--protocol", "jsonl", stdin="".join(json.dumps(r) + "\n" for r in requests))
    events = [json.loads(line) for line in raw.splitlines()]
    measurements = []
    for number in numbers:
        reply = [e for e in events if e["id"] == str(number)]
        done = [e["success"] for e in reply if e["kind"] == "complete"]
        output = "".join(e["text"] for e in reply if e["kind"] == "stream-output")
        if done != [True] or output.strip() != f'{{:id {number} :name "Ada"}}':
            raise RuntimeError(f"incorrect encoder result for {number}: {reply}")
        timing, = (e for e in reply if e["kind"] == "timings")
        phases = {p["phase"]: p["elapsed_ns"] / 1e6 for p in timing["timings"]}
        measurements.append({k: phases[k] for k in ("frontend-total", "generated-source", "odin-build", "controller-total")})
    warm = {k: median(item[k] for item in measurements[1:]) for k in measurements[0]}
    return dict(compiler=str(compiler), snapshot_bytes=size, checks=checks, first_ms=measurements[0],
                later_median_ms=warm, samples_ms=measurements[1:])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", nargs="+", type=lambda p: Path(p).resolve())
    parser.add_argument("--samples", type=int, default=5, help="distinct requests after the first")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="kvist-typed-edit-") as tmp:
        work = Path(tmp).resolve()
        for package in ("json", "model"):
            shutil.copytree(HERE / package, work / package)
        print(json.dumps([measure(work, cli, work / f"cache-{i}", args.samples)
                          for i, cli in enumerate(args.compiler)], indent=2))
