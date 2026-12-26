"""Measure automatic collection dependency discovery in fresh CLI processes."""

import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
INC = "(defn bump [x: int] -> int (+ x 1))\n"
EAGER = INC + """(defn main []
  (let [xs ([]int [1 2 3])
        ys ({prefix}map bump xs) :defer]
    (println ({prefix}reduce + 0 ys))))"""
CASES = {
    "plain": "(defn main [] (println 9))",
    "map-type": "(defn size [xs: (map int int)] -> int (count xs))\n(defn main [] (println 9))",
    "transform": INC + "(defn main [] (println (transduce (map bump) + 0 ([]int [1 2 3]))))",
    "arr": '(import arr "kvist:arr")\n' + EAGER.format(prefix="arr."),
    "coll": '(import coll "kvist:coll")\n' + EAGER.format(prefix="coll."),
    "eager": EAGER.format(prefix=""),
}


def benchmark(work, command, samples):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    modes = ["legacy", "default", "experimental"]
    for mode in modes:
        flags = ["-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"] if mode == "experimental" else []
        if mode == "legacy":
            flags.append("-define:KVIST_CORE_COLLECTIONS=false")
        subprocess.run(["odin", "build", "src/cli/kvist", "-out:" + str(work / mode), *flags],
                       cwd=ROOT, env=env, check=True)

    rows = defaultdict(list)
    phases = defaultdict(lambda: defaultdict(list))
    timing = work / "timing.json"
    binary = work / "program"
    for case, program in CASES.items():
        source = work / case / "main.kvist"
        source.parent.mkdir()
        source.write_text("(package main)\n" + program + "\n")
        for i in range(samples):
            for mode in (reversed(modes) if i % 2 else modes):
                if (case == "coll" and mode != "experimental") or (case == "eager" and mode == "legacy"):
                    continue
                env["KVIST_CACHE_DIR"] = str(work / f"cache-{case}-{mode}-{i}")
                args = [work / mode, command, source, "--timings-json", timing]
                if command == "build":
                    args += ["--out", binary]
                for status in ("miss", "hit"):
                    subprocess.run(args, env=env, cwd=work, check=True)
                    report = json.loads(timing.read_text())
                    if (report["cache_status"], report["fingerprint_cache_status"]) != (status, status):
                        raise RuntimeError(f"expected {status} for {case}/{mode}, got {report}")
                    if status == "miss":
                        for phase in report["frontend"]:
                            phases[case, mode][phase["name"]].append(phase["duration_ms"])
                    rows[case, mode, status].append((
                        report["fingerprint_files_hashed"] + report["fingerprint_files_reused"],
                        report["dependency_discovery_ms"], report["cache_fingerprint_ms"],
                        report["frontend_ms"], report["odin"]["process_ms"], report["total_ms"],
                    ))
                    if command == "build" and subprocess.check_output([binary], env=env, cwd=work).strip() != b"9":
                        raise RuntimeError(f"wrong output for {case}/{mode}")

    print(f"{command}, {samples} pairs per row, medians in milliseconds")
    print("case mode cache files discovery fingerprint frontend odin total")
    for key, values in rows.items():
        files, *times = map(median, zip(*values))
        print(*key, int(files), *(f"{ms:.3f}" for ms in times))

    print("Cold frontend phases, medians in milliseconds")
    for key, measurements in phases.items():
        print(*key, *(f"{name}={median(times):.3f}" for name, times in measurements.items()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--command", choices=["frontend-check", "build"], default="frontend-check")
    parser.add_argument("--samples", type=int, default=9)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(dir=ROOT, prefix=".kvist-core-bench-") as tmp:
        benchmark(Path(tmp), args.command, args.samples)
