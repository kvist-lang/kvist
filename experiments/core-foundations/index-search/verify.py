"""Compare three searches on the same isolated copy of Ro's alert router."""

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
ROUTER = "src/alert_router.kvist"
TESTS = "tests/alert_router_test.kvist"
CONFIG = "ops/alert-router.example.json"
ARRAY = """  (let [[index _ _] (arr.find-indexed
                       (fn [_i: int c: Condition] -> bool
                         (and (= c.source source) (= c.component component)))
                       state.conditions)]
    index))"""
GENERIC = """  (find-index
    (fn [c: Condition] -> bool
      (and (= c.source source) (= c.component component)))
    state.conditions))"""


def verify(work, repo, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1", TMPDIR=str(work), FLAKSTAD_ALERT_ROUTER_CONFIG=str(work / CONFIG))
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

    for file in (ROUTER, TESTS, CONFIG, "src/infrastructure_health.kvist", "src/notification.kvist"):
        target = work / file
        target.parent.mkdir(exist_ok=True)
        target.write_bytes(subprocess.check_output(["git", "-C", repo, "show", f"{REV}:{file}"], env=env))

    def check(name, tests):
        generated = work / f"generated/{name}.odin"
        log = run(compiler, "test", TESTS, "--track-memory", "--ownership-audit", "--generated", generated)
        if f"Finished {tests} tests" not in log or "Memory tracking is enabled" not in log:
            raise RuntimeError(log[-1500:])
        warnings = Counter(re.findall(r"([^/\s]+\.kvist):\d+:\d+: (warning\[KVO.*)", log))
        print(f"{name} passed {tests} tests with {sum(warnings.values())} ownership warnings.")
        return warnings

    (work / "generated").mkdir()
    baseline = check("original", 13)
    with (work / TESTS).open("a") as target:
        target.write((HERE / "probe.kvist").read_text())
    router = work / ROUTER
    source = router.read_text()
    start = source.index("  (for [c i state.conditions]")
    end = source.index("(defn group-index", start)
    for name, body in (("loop", source[start:end].rstrip()), ("array", ARRAY), ("generic", GENERIC)):
        revised = source[:start] + body + "\n" + source[end:]
        if name == "array":
            revised = revised.replace('(import fmt ', '(import arr "kvist:arr")\n(import fmt ')
        router.write_text(revised)
        actual = check(name, 14)
        if actual != baseline:
            raise RuntimeError(f"{name} added {actual - baseline} and removed {baseline - actual}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True, help="local ro-agent-ops repository")
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-index-search-") as directory:
        verify(Path(directory).resolve(), args.ro.resolve(), args.compiler)
