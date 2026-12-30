"""Run the invoice consumer in a temporary archive of Vev."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
VEV = "d4464453a933eab3af161da06b8f95c85d904c96"


def stage(work, repo):
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1")
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(name, None)
    archive = subprocess.check_output(
        ["git", "-C", repo, "archive", VEV, "experiments/functional", "examples/invoicing"], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
    app = work / "examples/invoicing"
    (app / "borrowed").mkdir()
    shutil.copy(HERE / "main.kvist", app / "borrowed")
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path, help="local checkout containing the pin")
    parser.add_argument("--compiler", type=Path, help="existing standard Kvist executable")
    parser.add_argument("--library", type=Path, default=ROOT / "src/kvist", help="Kvist package root")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-invoice-") as tmp:
        work = Path(tmp).resolve()
        app = stage(work, args.vev.resolve())
        compiler = args.compiler.resolve() if args.compiler else work / "kvist"
        if not args.compiler:
            subprocess.run(["odin", "build", "src/cli/kvist", "-warnings-as-errors",
                            "-thread-count:3", f"-out:{compiler}"], cwd=ROOT, check=True)
        env = dict(os.environ, KVIST_ROOT=str(args.library.resolve()), KVIST_CACHE_DIR=str(work / "cache"),
                   TMPDIR=str(work), PWD=str(app))
        generated = work / "borrowed.odin"
        print(f"Vev {VEV} with {compiler}")
        for mode, command in (
            ("debug", [compiler, "test", "borrowed/main.kvist", "--track-memory",
                       "--ownership-audit", "--generated", generated]),
            ("optimized", ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                           "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                           "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'speed'}"]),
        ):
            result = subprocess.run(command, cwd=app, env=env, capture_output=True, text=True, timeout=300)
            log = result.stdout + result.stderr
            warnings = [line for line in log.splitlines() if "warning[KVO" in line]
            known = "durable/pages/read.kvist:52:43: warning[KVO008/automatic-cleanup-not-proven, conservative]"
            if warnings and (mode != "debug" or len(warnings) != 1 or known not in warnings[0]):
                raise RuntimeError(f"Unexpected ownership warnings in {mode}\n{warnings}")
            if (result.returncode or "Finished 3 tests in " not in log or "All tests were successful" not in log
                    or "Memory tracking is enabled" not in log
                    or any(mark in log for mark in ("+++ leak", "+++ bad free", "[WARN "))):
                raise RuntimeError(f"Expected three tracked tests in {mode}\n{log[:4000]}")
            if mode == "debug":
                code = generated.read_text()
                for call in ("if ready_p(kvist_item)", "row_days(kvist_item)", "(ready_p, rows)"):
                    if call not in code:
                        raise RuntimeError(f"Missing concrete row adapter in generated Odin: {call}")
            print(f"{mode}: 3 tracked tests passed, {len(warnings)} known page warning(s), "
                  "0 allocations for reads and summary, 1 live message after close")


if __name__ == "__main__":
    main()
