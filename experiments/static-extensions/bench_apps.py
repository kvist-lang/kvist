"""Measure cold builds, private package edits and cache hits in the example applications.

Run from the repository root with --compare /path/to/previous/kvist --samples 7.
Both compiler versions build the current examples against their own libraries.
"""

import argparse
from collections import defaultdict
import difflib
import json
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EDITS = {
    "ledger": ("balance/balance.kvist", "(< a.invoice.id b.invoice.id)", "(> a.invoice.id b.invoice.id)"),
    "dispatch": ("plan/plan.kvist", "(<= weight remaining)", "(< weight remaining)"),
}


def edit(app, sample):
    path, old, new = EDITS[app.name]
    source = app / path
    body = source.read_text()
    if body.count(old) != 1:
        raise RuntimeError(f"Expected exactly one {old} in {source}")
    source.write_text(body.replace(old, new))
    if app.name == "dispatch":
        return (app / "strict.txt").read_text()

    # Only invoices 12 and 15 have the same age. Reverse their tie-break.
    first, second = "12\tNord\t77\t6250\n", "15\tVest\t77\t20000\n"
    return sample.replace(first + second, second + first)


def trial(work, compiler, env, name):
    app = shutil.copytree(HERE / name, work / name)
    binary = work / "program"
    env = dict(env, KVIST_CACHE_DIR=str(work / "cache"))
    expected = (app / "sample.txt").read_text()
    for step in ("cold", "edit", "hit"):
        if step == "edit":
            changed = edit(app, expected)
            if changed == expected:
                raise RuntimeError(f"{name} needs distinct transcripts before and after the edit")
            expected = changed

        # Keep output names stable and collect each graph in an empty directory.
        graph = work / step / "main.odin"
        timing = work / f"{step}.json"
        binary.unlink(missing_ok=True)
        subprocess.run([compiler, "build", app / "main.kvist", "--out", binary,
                        "--generated", graph, "--timings-json", timing, "--ownership-audit"],
                       cwd=work, env=env, check=True)
        report = json.loads(timing.read_text())
        if report["cache_status"] != ("hit" if step == "hit" else "miss"):
            raise RuntimeError(f"{name} {step} unexpected cache status {report['cache_status']}")

        output = subprocess.check_output([binary, app / "sample.edn"], cwd=work, env=env, text=True)
        if output != expected:
            diff = difflib.unified_diff(expected.splitlines(True), output.splitlines(True),
                                        fromfile="expected", tofile="actual")
            raise RuntimeError(f"{name} {step} incorrect transcript\n{''.join(diff)}")

        files = {p.relative_to(graph.parent): p.read_bytes() for p in graph.parent.rglob("*.odin")}
        if graph.name not in (str(p) for p in files):
            raise RuntimeError(f"{name} {step} missing generated root")
        if step == "edit":
            edited = files
        if step == "hit" and files != edited:
            raise RuntimeError(f"{name} cache hit changed the emitted Odin graph")
        yield step, {
            "imports_reused": int(report["imports_reused"]),
            "packages_reused": report["packages_reused"],
            "packages_emitted": report["packages_emitted"],
            "odin_bytes": sum(map(len, files.values())),
            "frontend_ms": report["frontend_ms"],
            "odin_ms": report["odin"]["process_ms"],
            "total_ms": report["total_ms"],
            **{p["name"] + "_ms": p["duration_ms"] for p in report.get("frontend", [])},
        }


def benchmark(work, compare, samples, apps):
    roots = {"before": compare, "after": ROOT} if compare else {"current": ROOT}
    variants = {}
    for label, root in roots.items():
        folder = work / label
        folder.mkdir()
        compiler = folder / "kvist"
        env = dict(os.environ, KVIST_ROOT=str(root / "src/kvist"), TMPDIR=str(folder) + os.sep)
        env.pop("KVIST_NO_COMPILE_CACHE", None)
        subprocess.run(["odin", "build", "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true",
                        "-out:" + str(compiler)], cwd=root, env=env, check=True)
        variants[label] = compiler, env

    rows = defaultdict(list)
    for i in range(samples):
        for name in apps:
            # Alternate the order of the two compilers between pairs.
            for label in (reversed(variants) if i % 2 else variants):
                compiler, env = variants[label]
                with tempfile.TemporaryDirectory(dir=compiler.parent) as folder:
                    for step, values in trial(Path(folder), compiler, env, name):
                        rows[name, label, step].append(values)

    # Exact hits omit frontend phases. Use the union across both compilers.
    fields = dict.fromkeys(key for row in rows.values() for sample in row for key in sample)
    print(f"Median of {samples} builds per row")
    print("app version step", *fields)
    for key, row in rows.items():
        cells = []
        for field in fields:
            value = median(sample.get(field, 0) for sample in row)
            cells.append(f"{value:.3f}" if field.endswith("_ms") else f"{value:g}")
        print(*key, *cells)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compare", type=Path, help="previous Kvist source checkout")
    parser.add_argument("--samples", type=int, default=5, help="cold/edit/hit trials per compiler and app")
    parser.add_argument("--app", choices=EDITS, help="run only one application")
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    with tempfile.TemporaryDirectory(prefix="kvist-apps-") as tmp:
        benchmark(Path(tmp).resolve(), args.compare.resolve() if args.compare else None,
                  args.samples, [args.app] if args.app else EDITS)
