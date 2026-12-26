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
CASES = {
    "arr": ('(import arr "kvist:arr")', "arr."),
    "core": ("", ""),
}


def measure(work, compiler, command, case, env):
    imports, prefix = CASES[case]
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
            source.write_text(PROGRAM.format(imports=imports, prefix=prefix, increment=increment))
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


def benchmark(work, compiler, samples):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if compiler is None:
        compiler = work / "kvist"
        subprocess.run(["odin", "build", "src/cli/kvist",
                        "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler)],
                       env=env, cwd=ROOT, check=True)

    print(f"Samples per row = {samples}, median package counts and times in milliseconds")
    for command in ("frontend-check", "build"):
        rows = defaultdict(lambda: defaultdict(list))
        for i in range(samples):
            for case in (reversed(CASES) if i % 2 else CASES):
                trial = work / f"{command}-{case}-{i}"
                trial.mkdir()
                env["KVIST_CACHE_DIR"] = str(trial / "cache")
                for step, data in measure(trial, compiler, command, case, env):
                    for name, value in data.items():
                        rows[case, step][name].append(value)
        # Exact hits omit the frontend phases in --timings-json.
        fields = dict.fromkeys(field for row in rows.values() for field in row)
        print("command case step", *fields)
        for key, data in rows.items():
            cells = []
            for field in fields:
                value = median(data.get(field, [0]))
                cells.append(f"{value:g}" if field in ("reused", "emitted") else f"{value:.3f}")
            print(command, *key, *cells, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="prebuilt experimental Kvist CLI")
    parser.add_argument("--samples", type=int, default=5)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="kvist-core-edits-") as tmp:
        benchmark(Path(tmp).resolve(), args.compiler.resolve() if args.compiler else None, args.samples)
