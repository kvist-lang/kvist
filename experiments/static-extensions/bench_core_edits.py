"""Measure cold compilation, a body-only edit and an exact cache hit in fresh CLI processes."""

import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PROGRAM = """(package main)
{imports}
(defn bump [x: int] -> int (+ x {increment}))
(defn main []
  (let [xs ([]int [1 2 3])
        ys ({prefix}map bump xs) :defer]
    (println ({prefix}reduce + 0 ys))))
"""
DATA_PROGRAM = """(package main)
(import data "kvist:data")
(defn bump [x: int] -> int (+ x {increment}))
(defn main [] (let [xs: Data [1 2 3]] (println (* 3 (bump (- (data.count xs) 1))))))
"""
CASES = {
    "arr": ('(import arr "kvist:arr")', "arr."),
    "core": ("", ""),
    "data": ("", ""),
}


def program(case, increment):
    imports, prefix = CASES[case]
    template = DATA_PROGRAM if case == "data" else PROGRAM
    return template.format(imports=imports, prefix=prefix, increment=increment)


def measure(work, compiler, command, case, env):
    source = work / "main.kvist"
    timing = work / "timing.json"
    binary = work / "program"
    args = [compiler, command, source, "--timings-json", timing]
    if command == "build":
        args += ["--out", binary]

    # Change one digit in the application's callback. Leave signatures,
    # imports and the library unchanged. Do not touch the file on a hit.
    for step, increment in (("cold", 1), ("edit", 2), ("hit", 2)):
        if step != "hit":
            source.write_text(program(case, increment))
        if command == "build":
            binary.unlink(missing_ok=True)
        subprocess.run(args, cwd=work, env=env, check=True)
        report = json.loads(timing.read_text())
        expected = "hit" if step == "hit" else "miss"
        if report["cache_status"] != expected:
            raise RuntimeError(f"{command} {case} {step} expected {expected}, got {report}")
        if "imports_reused" in report and report["imports_reused"] != (step == "edit"):
            raise RuntimeError(f"{command} {case} {step} unexpected import reuse: {report}")
        if command == "build":
            actual = subprocess.check_output([binary], cwd=work, env=env).strip()
            if actual != str(6 + 3 * increment).encode():
                raise RuntimeError(f"{case} {step} produced {actual!r}")

        phases = {p["name"]: p["duration_ms"] for p in report.get("frontend", [])}
        yield step, {
            "reused": report["packages_reused"],
            "emitted": report["packages_emitted"],
            "frontend": report["frontend_ms"],
            "odin": report["odin"]["process_ms"],
            "total": report["total_ms"],
            **phases,
            "other_frontend": report["frontend_ms"] - sum(phases.values()),
        }


def measure_sizes(work, compiler, env):
    # Keep file and binary names identical. The name of the generated
    # file contributes to the relative package imports in the root.
    print("case packages odin_bytes binary_bytes")
    for case in CASES:
        trial = work / case
        trial.mkdir()
        source, binary = trial / "main.kvist", trial / "app"
        source.write_text(program(case, 1))
        graph = trial / "out/main.odin"
        subprocess.run([compiler, "build", source, "--out", binary, "--generated", graph],
                       env=dict(env, KVIST_CACHE_DIR=str(trial / "cache")), cwd=trial, check=True)
        if subprocess.check_output([binary], cwd=trial, env=env).strip() != b"9":
            raise RuntimeError(f"Invalid result from {case}")
        files = sorted(graph.parent.rglob("*.odin"))
        if graph not in files:
            raise RuntimeError(f"Missing generated root for {case}")
        print(case, len(files), sum(f.stat().st_size for f in files), binary.stat().st_size)
        for path in files:
            print(" ", path.relative_to(graph.parent), path.stat().st_size)


def benchmark(work, compiler, samples, sizes_only=False, compare=None):
    variants = {}
    roots = {"before": compare, "after": ROOT} if compare else {"current": ROOT}
    for label, root in roots.items():
        folder = work / label
        folder.mkdir()
        env = dict(os.environ, KVIST_ROOT=str(root / "src/kvist"), TMPDIR=str(folder) + os.sep)
        env.pop("KVIST_NO_COMPILE_CACHE", None)
        cli = compiler if label != "before" else None
        if cli is None:
            cli = folder / "kvist"
            subprocess.run(["odin", "build", "src/cli/kvist",
                            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(cli)],
                           env=env, cwd=root, check=True)
        variants[label] = cli, env
        if sizes_only:
            if compare:
                print(label)
            measure_sizes(folder, cli, env)
    if sizes_only:
        return

    print(f"Samples per row = {samples}, median package counts and times in milliseconds")
    for command in ("frontend-check", "build"):
        rows = defaultdict(lambda: defaultdict(list))
        for i in range(samples):
            for case in (reversed(CASES) if i % 2 else CASES):
                for label in (reversed(variants) if i % 2 else variants):
                    cli, env = variants[label]
                    trial = work / label / f"{command}-{case}-{i}"
                    trial.mkdir()
                    env["KVIST_CACHE_DIR"] = str(trial / "cache")
                    for step, data in measure(trial, cli, command, case, env):
                        key = (case, label, step) if compare else (case, step)
                        for name, value in data.items():
                            rows[key][name].append(value)
        # Exact hits omit the frontend phases in --timings-json.
        fields = dict.fromkeys(field for row in rows.values() for field in row)
        print("command case version step" if compare else "command case step", *fields)
        for key, data in rows.items():
            cells = []
            for field in fields:
                value = median(data.get(field, [0]))
                cells.append(f"{value:g}" if field in ("reused", "emitted") else f"{value:.3f}")
            print(command, *key, *cells, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="prebuilt experimental Kvist CLI")
    parser.add_argument("--compare", type=Path, help="previous Kvist source checkout to build and measure alongside this one")
    parser.add_argument("--samples", type=int, default=5)
    parser.add_argument("--sizes-only", action="store_true",
                        help="build all cold cases once and report generated and native byte counts")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="kvist-core-edits-") as tmp:
        benchmark(Path(tmp).resolve(), args.compiler.resolve() if args.compiler else None,
                  args.samples, args.sizes_only, args.compare.resolve() if args.compare else None)
