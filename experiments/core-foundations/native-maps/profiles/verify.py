"""Compare the same projection with scans and an index in a pinned Ro Next package."""
import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
REV = "f6ef5a3bed0d97ea608a30b6da8d2ae42cf821d7"
BUNDLE = "src/target_config_bundle/bundle.kvist"
TESTS = "tests/target-config-bundle-test.kvist"
VISITS = {
    "empty": (0, 0),
    "first": (1, 3),
    "fixture": (4, 3),
    "mixed": (21, 4),
    "unknown": (4, 4),
    "duplicate": (24, 5),
    "distinct": (136, 16),
}


def verify(work, repo, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1", TMPDIR=str(work) + os.sep, GIT_CEILING_DIRECTORIES=str(work))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)

    def run(*args, cwd=work):
        result = subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        if result.returncode or any(m in log for m in ("+++ leak", "[WARN ")):
            raise RuntimeError(f"{args}\n{log[-2000:]}")
        return result.stdout if args[0] == "git" else log

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-thread-count:2", "-warnings-as-errors",
            "-out:" + str(compiler), cwd=ROOT)

    def tracked(cwd, entry, count):
        log = run(compiler, "test", entry, "--track-memory", "--ownership-audit", cwd=cwd)
        if f"Finished {count} tests" not in log or "Memory tracking is enabled" not in log:
            raise RuntimeError(log[-1200:])
        return log

    def warnings(log):
        # Keep the source file, warning code and explanation. The added lines shift locations.
        return Counter(re.findall(r"([^/\s]+\.kvist):\d+:\d+: (warning\[KVO.*)", log))

    local = tracked(work, HERE / "main.kvist", 4)
    if "warning[KVO" in local:
        raise RuntimeError(local)
    print("Four native and managed projection tests passed.")
    sources = {}
    for path in (BUNDLE, TESTS, "src/target_domain/domain.kvist", "src/target_config_plan/plan.kvist"):
        sources[path] = run("git", "-C", repo, "show", f"{REV}:{path}")

    for i, mode in enumerate(("scan", "index")):
        copy = work / mode
        for file, source in sources.items():
            target = copy / file
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(source)
        if i == 0:
            baseline = warnings(tracked(copy, TESTS, 17))
            print(f"Ro's 17 unmodified tests passed with {sum(baseline.values())} existing warnings.")
        else:
            run("git", "apply", HERE / "index.patch", cwd=copy)

        bundle = copy / BUNDLE
        text = bundle.read_text().replace('(import arr ', '(import mem "core:mem")\n(import arr ', 1)
        start = text.index("(for [index (arr.range (data.count actors))]")
        pos = text.index("(let [actor (data.item-at actors index)]", start)
        text = text[:pos] + "(inc! actor-visits)\n    " + text[pos:]
        bundle.write_text(text + "\n" + (HERE / "probe.kvist.in").read_text())
        (copy / TESTS).write_text(sources[TESTS] + "\n" + (HERE / "cases.kvist.in").read_text())
        log = tracked(copy, TESTS, 19)
        if warnings(log) != baseline:
            raise RuntimeError(f"Changed ownership diagnostics for {mode}\n{log}")
        rows = [line.split()[1:] for line in log.splitlines() if line.startswith("profiles ")]
        if sorted(row[0] for row in rows) != sorted(VISITS):
            raise RuntimeError(log)
        print(mode, "case visits allocations total peak live")
        for name, *values in sorted(rows):
            visits, allocations, total, peak, live = map(int, values)
            if visits != VISITS[name][i] or live != 0 or allocations < 1 or not total >= peak > 0:
                raise RuntimeError(f"Unexpected {mode} measurement for {name}: {values}")
            print(mode, name, *values)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True, help="Local ro-next Git repository")
    parser.add_argument("--compiler", type=Path, help="Existing Kvist CLI from this source tree")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-profiles-") as scratch:
        verify(Path(scratch).resolve(), args.ro.resolve(), args.compiler and args.compiler.resolve())
