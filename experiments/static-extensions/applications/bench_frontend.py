"""Measure uncached Kvist analysis and emission on the pinned Kimen and Vev sources."""

import argparse
import json
import os
from pathlib import Path
from statistics import median
import tempfile

from verify import ROOT, run, snapshot


def measure(args, work):
    inputs = {
        "kimen": snapshot(args.repos, work, "kimen") / "src/main.kvist",
        "vev": snapshot(args.repos, work, "vev") / "src/vev_cli/main.kvist",
    }
    variants = {}
    for label, root in (("before", args.compare.resolve()), ("after", ROOT)):
        folder = work / label
        folder.mkdir()
        compiler = folder / "kvist"
        env = dict(os.environ, KVIST_ROOT=str(root / "src/kvist"), TMPDIR=str(folder) + os.sep,
                   KVIST_NO_COMPILE_CACHE="1", KVIST_CACHE_DIR=str(folder / "cache"))
        run("odin", "build", "src/cli/kvist", "-out:" + str(compiler), cwd=root, env=env)
        variants[label] = compiler, env

    print("application version analysis_ms emission_ms frontend_ms warnings")
    for name, source in inputs.items():
        rows = {label: [] for label in variants}
        diagnostics = {}
        for i in range(args.samples):
            for label in (reversed(variants) if i % 2 else variants):
                compiler, env = variants[label]
                report = work / f"{name}-{label}-{i}.json"
                check = run(compiler, "frontend-check", source, "--ownership-audit",
                            "--timings-json", report, cwd=work, env=env)
                if diagnostics.setdefault(label, check.stderr) != check.stderr:
                    raise RuntimeError(f"{name} {label}: diagnostic output changed between samples")
                times = json.loads(report.read_text())
                phases = {item["name"]: item["duration_ms"] for item in times["frontend"]}
                if times["cache_status"] == "hit" or phases["analysis"] <= 0:
                    raise RuntimeError("Expected uncached analysis")
                rows[label].append((phases["analysis"], phases["emission"], times["frontend_ms"]))
        for label, samples in rows.items():
            print(name, label, *(f"{median(values):.2f}" for values in zip(*samples)),
                  diagnostics[label].count("warning["), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True)
    parser.add_argument("--compare", type=Path, required=True)
    parser.add_argument("--samples", type=int, default=3)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="kvist-frontend-") as tmp:
        measure(args, Path(tmp).resolve())
