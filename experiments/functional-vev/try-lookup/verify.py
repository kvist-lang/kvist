"""Compare explicit pairs with try on two Vev representations."""

from pathlib import Path
import subprocess
import sys


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from transactions.verify import snapshot


VEV = "f70d79f96329885cf381e606d22d696701fc221d"
SUITE = Path("experiments/functional/try-lookup/main.kvist")


def run(work, compiler, env, variant, source):
    (work / SUITE).write_text(source)
    generated = work / f"{variant}.odin"
    for build, command in (
        ("debug", [compiler, "test", SUITE, "--track-memory", "--ownership-audit", "--generated", generated]),
        ("optimized", ["odin", "test", generated, "-file", "-warnings-as-errors", "-o:speed",
                       "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                       "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / variant}"]),
    ):
        result = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        if (result.returncode or "Finished 2 tests in " not in log
                or "Memory tracking is enabled" not in log or "All tests were successful" not in log
                or any(mark in log for mark in ("warning[", "[WARN ", "+++ leak", "+++ bad free"))):
            raise RuntimeError(f"{variant} {build} failed\n{log[:4000]}")
        print(f"{variant} {build} passed both tracked tests")


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        (work / SUITE.parent).mkdir()
        source = (HERE / "main.kvist").read_text()
        expression = "(let [item (try (v.get db id key))]\n    (return item true))"
        if source.count(expression) != 2:
            raise ValueError("Expected one try call per reader")
        baseline = source.replace(expression, "(let [[item ok] (v.get db id key)] (return item ok))")
        run(work, compiler, env, "pairs", baseline)
        run(work, compiler, env, "propagate", source)


if __name__ == "__main__":
    main()
