"""Exercise a typed review query against an archived Ro Next planner."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from verify import BUNDLE, PLAN, RO, ROOT, require


def verify(args, work):
    cli = args.compiler.resolve()
    env = dict(PATH=os.environ["PATH"], HOME=str(work), TMPDIR=str(work), GIT_NO_LAZY_FETCH="1",
               KVIST_ROOT=str(args.library.resolve()), KVIST_CACHE_DIR=str(work / "cache"),
               RO_QUERY_SNAPSHOT=str(HERE.parent / "snapshot.edn"))
    archive = subprocess.check_output(["git", "-C", args.ro.resolve(), "archive", RO,
                                       BUNDLE, PLAN, "src/target_domain/domain.kvist"], env=env)
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, env=env, check=True)
    for package in (HERE.parent / "preview", HERE / "review", HERE / "checks"):
        shutil.copytree(package, work / package.name)

    def run(*command, reject=False):
        result = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        require((result.returncode != 0) == reject, log[-2400:])
        for line in log.splitlines():
            if "warning[" in line:
                require("bundle.kvist:1221:30: warning[KVO008/" in line, line)
        return log

    def tracked(label, *command):
        log = run(*command)
        require("Finished 4 tests in " in log and "All tests were successful" in log
                and "Memory tracking is enabled" in log
                and not any(x in log for x in ("+++ leak", "+++ bad free", "[WARN ")), log[-1800:])
        print(f"{label} passed 4 tracked tests, {log.count('warning[KVO008/')} known bundle warning(s)")

    print("Ro Next", RO)
    tracked("debug", cli, "test", "checks/main.kvist", "--ownership-audit", "--track-memory",
            "--generated", work / "checks.odin")
    tracked("optimized", "odin", "test", "checks.odin", "-file", "-o:speed", "-warnings-as-errors",
            "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:tests")
    (work / "invalid").mkdir()
    shutil.copyfile(HERE / "invalid.kvist.in", work / "invalid/main.kvist")
    log = run(cli, "check", "invalid/main.kvist", reject=True)
    require("invalid/main.kvist:6:21:" in log and "q.width returns multiple values" in log, log)
    print("map rejected the optional reader at q.width")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=ROOT / "src/kvist")
    with tempfile.TemporaryDirectory(prefix="ro-review-") as directory:
        verify(parser.parse_args(), Path(directory).resolve())
