"""Replay Vev's typed attributes in a temporary copy, then add Callable readers."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "b2bb9c610414d97be0ecdd493dc62b3f7bcbbf2b"
TRIALS = Path("experiments/functional/api-trials")
KNOWN = "durable/pages/read.kvist:53:43: warning[KVO008/automatic-cleanup-not-proven, conservative]"


def check(work, env, cli, label, count):
    result = subprocess.run(
        [cli, "test", TRIALS / "attributes/main.kvist", "--track-memory", "--ownership-audit",
         "--generated", work / f"{label}.odin"],
        cwd=work, env=env, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    warnings = [line for line in log.splitlines() if "warning[" in line]
    if (result.returncode or f"Finished {count} tests in " not in log
            or "All tests were successful" not in log or "Memory tracking is enabled" not in log
            or any(x in log for x in ("+++ leak", "+++ bad free", "[WARN "))
            or len(warnings) > 1 or any(KNOWN not in line for line in warnings)):
        raise RuntimeError(f"{label} failed\n{log[:4000]}")
    print(f"{label}: {count} tracked tests, {len(warnings)} known page warning(s)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-attrs-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(
            ["git", "-C", args.vev.resolve(), "archive", VEV, "experiments/functional"], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        check(work, env, args.compiler.resolve(), "original", 8)
        for package in ("named", "attributes"):
            shutil.copyfile(HERE / f"{package}.kvist.in", work / TRIALS / package / "callable.kvist")
        check(work, env, args.compiler.resolve(), "callable", 9)

        # Keep the same consumer and constants, move only the registrations.
        (work / TRIALS / "named/callable.kvist").unlink()
        shutil.copyfile(HERE / "entry.kvist.in", work / TRIALS / "attributes/entry.kvist")
        check(work, env, args.compiler.resolve(), "entry", 9)


if __name__ == "__main__":
    main()
