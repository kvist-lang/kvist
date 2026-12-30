"""Compare the pinned Ro backup check with a short-circuiting projection."""

import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REV = "d786250540e515a730e2e3c2edd0a32917393e6a"
SOURCE = "src/infrastructure_health.kvist"
TESTS = "tests/infrastructure_health_test.kvist"
PROBE = "probe/probe.kvist"
SPLIT = 'component (get (strings.split incident.key ":") 0)'
BORROW = 'key incident.key [component _] (strings.split_iterator (addr key) ":")'
FIND = """    (let [[check _] (find
                      (fn [check: Check] -> bool
                        (and (= check.component component) check.ok
                             (> check.observed_at incident.last_seen)
                             (<= check.observed_at (+ input.now 60))))
                      input.checks)]
      check.observed_at)))"""
SOME = """    (let [[stamp _] (some
                      (fn [check: Check] -> [value: f64, ok: bool]
                        (return check.observed_at
                          (and (= check.component component) check.ok
                               (> check.observed_at incident.last_seen)
                               (<= check.observed_at (+ input.now 60)))))
                      input.checks)]
      stamp)))"""


def verify(work, repo, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1", TMPDIR=str(work))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)

    def run(*args):
        p = subprocess.run(args, cwd=work, capture_output=True, env=env, text=True, timeout=180)
        log = p.stdout + p.stderr
        if p.returncode or "+++ leak" in log or "[WARN " in log:
            raise RuntimeError(f"{args}\n{log[-3000:]}")
        return log

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-thread-count:2", "-warnings-as-errors",
            f"-out:{compiler}")

    for file in (SOURCE, TESTS, "src/notification.kvist"):
        target = work / file
        target.parent.mkdir(exist_ok=True)
        target.write_bytes(subprocess.check_output(["git", "-C", repo, "show", f"{REV}:{file}"], env=env))
    (work / PROBE).parent.mkdir()
    probe = (HERE / "probe.kvist").read_text()
    (work / "generated").mkdir()

    def check(name, file, expected, *flags):
        log = run(compiler, "test", file, "--ownership-audit", "--generated",
                  work / f"generated/{name}.odin", *flags)
        if expected not in log or (flags and "Memory tracking is enabled" not in log):
            raise RuntimeError(log[-1500:])
        warnings = Counter(re.findall(r"([^/\s]+\.kvist):\d+:\d+: (warning\[KVO.*)", log))
        print(f"{name} passed with {sum(warnings.values())} ownership warnings.")
        return warnings

    source = work / SOURCE
    loop = source.read_text()
    start = loop.index("    (for [check input.checks]", loop.index("(defn backup-success "))
    end = loop.index("(defn can-clear?", start)
    if loop.count(SPLIT) != 1:
        raise RuntimeError("expected one backup key split")
    baseline = {}
    for name, search in (("loop", loop[start:end]), ("find", FIND + "\n"), ("some", SOME + "\n")):
        body = loop[:start] + search + loop[end:]
        source.write_text(body)
        suite = check(name, TESTS, "Finished 21 tests")
        (work / PROBE).write_text(probe)
        split = check(f"{name}-split", PROBE, "Finished 1 test ", "--track-memory")
        source.write_text(body.replace(SPLIT, BORROW))
        (work / PROBE).write_text(probe.replace("(= allocations 3)", "(= allocations 0)"))
        borrowed = check(f"{name}-iterator", PROBE, "Finished 1 test ", "--track-memory")
        for test, actual in (("suite", suite), ("probe", split), ("probe", borrowed)):
            expected = baseline.setdefault(test, actual)
            if actual != expected:
                raise RuntimeError(f"{test} added {actual - expected} and removed {expected - actual}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True, help="local ro-agent-ops repository")
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-first-success-") as directory:
        verify(Path(directory).resolve(), args.ro.resolve(), args.compiler)
