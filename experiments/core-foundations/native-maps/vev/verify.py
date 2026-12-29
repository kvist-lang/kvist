"""Compare Vev's actual affected-suite selector with two path indexes, offline."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
VEV = "5b7f4040d55498d568d97e0e3b84931d4b79c783"
EXTENSIONS = "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"


def run(*args, cwd, env):
    result = subprocess.run(args, cwd=cwd, env=env, text=True, capture_output=True, timeout=180)
    if result.returncode:
        raise RuntimeError(f"{args}\n{result.stdout[-1200:]}\n{result.stderr[-1200:]}")
    if args[0] != "git" and any(msg in result.stdout + result.stderr
                                for msg in ("warning[KVO", "+++ leak", "[WARN ")):
        raise RuntimeError(f"Unexpected diagnostic for {args}\n{result.stderr[-1200:]}")
    return result


def snapshot(vev, work, env):
    # Only source files enter the temporary build. Read the suite list from
    # the same commit without executing any of the checkout's shell scripts.
    def git(*args):
        return run("git", "-C", vev, *args, cwd=work, env=env).stdout

    root = "experiments/functional"
    folder = work / "functional"
    for name in git("ls-tree", "-r", "--name-only", VEV, "--", root).splitlines():
        if name.endswith((".kvist", ".odin")):
            dest = folder / Path(name).relative_to(root)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(git("show", f"{VEV}:{name}"))
    script = git("show", f"{VEV}:{root}/check.sh")
    suites = re.search(r"^suites=\(([^)]+)\)", script, re.M).group(1).split()
    return folder, [name + "/main.kvist" for name in suites]


def check(vev, work):
    library = ROOT / "src/kvist"
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1", TMPDIR=str(work) + os.sep,
               GIT_CEILING_DIRECTORIES=str(work))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    folder, suites = snapshot(vev, work, env)
    for name, flags in [("standard", []), ("extensions", [EXTENSIONS])]:
        run("odin", "build", "src/cli/kvist", "-thread-count:2", "-warnings-as-errors",
            *flags, "-out:" + str(work / name), cwd=ROOT, env=env)
        tests = run(work / name, "test", HERE / "main.kvist", "--track-memory",
                    "--ownership-audit", cwd=work, env=env)
        if "Finished 4 tests" not in tests.stdout + tests.stderr:
            raise RuntimeError("Missing native map tests in the " + name + " build")
        print(name, "passed four tracked tests", flush=True)

    def build(name):
        generated = work / (name + ".odin")
        run(work / "extensions", "compile", "graph/compiler/main.kvist",
            "--ownership-audit", "-o", generated, cwd=folder, env=env)
        run("odin", "build", generated, "-file", "-thread-count:2", "-warnings-as-errors",
            "-collection:vevtools=" + str(ROOT / "src/odin"), EXTENSIONS,
            "-out:" + str(work / name), cwd=folder, env=env)

    build("original")
    shutil.copytree(HERE / "flags", folder / "graph/flags")
    run("git", "apply", HERE / "report.patch", cwd=folder, env=env)
    build("probe")

    def select(name, mode, changed):
        return run(work / name, mode, str(library) + "/", *suites, "--",
                   str(folder) + "/", "--", *changed, cwd=folder, env=env)

    catalog = select("probe", "catalog", [])
    files = sorted(catalog.stdout.splitlines())
    summary = catalog.stderr.splitlines()[0]
    if not set(suites).issubset(files) or len(set(files)) != len(files) or f", {len(files)} files," not in summary:
        raise RuntimeError("Incomplete compiler input catalog")
    print(summary, flush=True)
    sample = "contacts/contacts.kvist"
    cases = [([], "NoInput"), (["unknown.kvist"], "Unknown"),
             ([sample, "unknown.kvist"], "Unknown"), ([sample, sample], "Exact"),
             ([sample, "graph/main.kvist"], "Exact")]
    cases.extend(([path], "Exact") for path in files)
    costs = set()
    for changed, coverage in cases:
        baseline = select("original", "affected", changed)
        probe = select("probe", "affected", changed)
        status = baseline.stderr.splitlines()[-1]
        if (baseline.stdout != probe.stdout or not status.startswith(coverage + ": ")
                or status not in probe.stderr.splitlines()
                or coverage != "Exact" and baseline.stdout.splitlines() != suites):
            raise RuntimeError(f"Selector mismatch for {changed}: {status}\n{probe.stderr}")
        rows = [line.split() for line in probe.stderr.splitlines() if line.startswith("flags ")]
        if [r[1] for r in rows] != ["Stream", "Fused", "Projected"]:
            raise RuntimeError(f"Missing allocation results: {rows}")
        for expected, row in enumerate(rows):
            hits, allocations, frees, total, peak, live = map(int, row[2:])
            if (hits != len(probe.stdout.splitlines()) or allocations != expected
                    or frees != allocations or live != 0):
                raise RuntimeError(f"Unexpected cost for {changed}: {row}")
            costs.add((expected, row[1], total, peak))
    print(f"{len(cases)} comparisons matched the original selector, including output order.")
    for count, method, total, peak in sorted(costs):
        print(f"{method}: {count} allocations, {total} bytes allocated, {peak} peak, 0 live")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True, help="Local Vev repository")
    with tempfile.TemporaryDirectory(prefix="kvist-map-application-") as scratch:
        check(parser.parse_args().vev.resolve(), Path(scratch).resolve())
