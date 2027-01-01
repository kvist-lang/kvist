"""Run Vev's checked ledger with generated attributes and a separate query package."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "4c4371ea7e1c1471f96818cde9cd523369886266"
CHECKED = Path("experiments/functional/api-trials/checked")


def stage(work, repo, env):
    archive = subprocess.check_output(
        ["git", "-C", repo, "archive", VEV, "experiments/functional", "examples/invoicing"], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
    suite = work / CHECKED
    module = suite / "ledger/view.kvist"
    source = module.read_text().replace(
        '(import "kvist:protocols" :refer [extend-type Callable])',
        '(import "kvist:protocols" :refer [extend-type])\n(import "kvist:protocols/readers" :refer [defreader])')
    for ty in ("Code", "Amount", "Paid", "Customer"):
        attr = ty.lower()
        source = source.replace(f"(defstruct {ty} [])\n", "").replace(f"(def {attr} ({ty}))\n", "")
        source = source.replace(f"(extend-type {ty} Callable (invoke invoke-{attr}))",
                                f"(defreader {ty} {attr} invoke-{attr})")
    if source.count("(defreader ") != 4:
        raise RuntimeError("Expected four reader declarations in the checked ledger")
    module.write_text(source)
    (suite / "balances").mkdir()
    shutil.copyfile(HERE / "balances.kvist", suite / "balances/balances.kvist")
    shutil.copyfile(HERE / "client.kvist.in", suite / "client.kvist")
    for case in ("invalid", "wrong-source"):
        (suite / case).mkdir()
        shutil.copyfile(HERE / f"{case}.kvist.in", suite / case / "main.kvist")


def verify(work, cli, env):
    def run(*cmd, diagnostic=None):
        proc = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = proc.stdout + proc.stderr
        if diagnostic:
            if proc.returncode == 0 or diagnostic not in log:
                raise RuntimeError(f"Expected {diagnostic!r}\n{log}")
            print(f"Rejected {diagnostic}")
        elif (proc.returncode or "Finished 10 tests in " not in log
              or "All tests were successful" not in log or "Memory tracking is enabled" not in log
              or any(s in log for s in ("warning[", "+++ leak", "+++ bad free", "[WARN "))):
            raise RuntimeError(f"Ledger tests failed\n{log}")

    run(cli, "test", CHECKED / "main.kvist", "--ownership-audit", "--track-memory",
        "--generated", "checked.odin")
    run("odin", "test", "checked.odin", "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:checked-tests")
    print("10 tracked tests passed in both builds, zero allocations for the balance queries")
    run(cli, "check", CHECKED / "invalid/main.kvist",
        diagnostic="invalid/main.kvist:5:19: v.amount returns multiple values. This callback needs one result")
    run(cli, "check", CHECKED / "wrong-source/main.kvist",
        diagnostic="wrong-source/main.kvist:5:23: transform callback expects Entity but pipeline has int")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-ledger-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        print(f"Vev {VEV} with {args.compiler.resolve()}")
        stage(work, args.vev.resolve(), env)
        verify(work, args.compiler.resolve(), env)


if __name__ == "__main__":
    main()
