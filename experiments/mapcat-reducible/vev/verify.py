"""Compare a nested mapcat with Vev's hand-written invoice join in a local archive."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "0f284fcdfd9f971dd3e28d6bb03981418bafd708"
SUITE = Path("experiments/functional/api-trials/collections")


def check(work, env, cli, label, count):
    result = subprocess.run(
        [cli, "test", SUITE / "main.kvist", "--track-memory", "--ownership-audit",
         "--generated", work / f"{label}.odin"],
        cwd=work, env=env, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    if (result.returncode or f"Finished {count} tests in " not in log
            or "All tests were successful" not in log or "Memory tracking is enabled" not in log
            or any(x in log for x in ("+++ leak", "+++ bad free", "[WARN ", "warning["))):
        raise RuntimeError(f"{label} failed\n{log[:4000]}")
    print(f"{label}: {count} tracked tests")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-mapcat-vev-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(
            ["git", "-C", args.vev.resolve(), "archive", VEV, "experiments/functional"], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        check(work, env, args.compiler.resolve(), "original", 9)
        shutil.copyfile(HERE / "collections.kvist.in", work / SUITE / "mapcat.kvist")
        check(work, env, args.compiler.resolve(), "mapcat", 11)


if __name__ == "__main__":
    main()
