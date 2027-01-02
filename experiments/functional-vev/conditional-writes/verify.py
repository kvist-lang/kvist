"""Check conditional handle bindings before and during Vev invoice writes."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check


VEV = "f70d79f96329885cf381e606d22d696701fc221d"
APP = Path("examples/invoicing")
SUITE = APP / "conditional-writes/main.kvist"


def check_publication(work, env, compiler):
    billing = work / APP / "billing/billing.kvist"
    original = billing.read_text()
    start = original.index("  (when edit.clear\n", original.index("(defn edit-days "))
    for name, expected in (
        ("publish", "destructuring requires calls with known result signatures"),
        ("typed", "cannot prove a common live input for result 1 of type v__DB"),
    ):
        billing.write_text(original[:start] + (HERE / f"{name}.kvist.in").read_text())
        result = subprocess.run([compiler, "compile", SUITE, "-o", work / f"{name}.odin"],
                                cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        if result.returncode != 1 or "billing/billing.kvist:" not in log or expected not in log:
            raise RuntimeError(f"Expected {name} rejection at edit-days\n{log[:2000]}")
        print(f"{name} rejected as expected ({expected})")
    billing.write_text(original)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-conditional-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(["git", "-C", args.vev.resolve(), "archive", VEV,
                                           "experiments/functional", APP], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        compiler = args.compiler.resolve()
        suite = work / SUITE
        suite.parent.mkdir()
        source = (HERE / "main.kvist").read_text()
        start = source.index("  (let ", source.index("(defn- edit-terms "))
        end = source.index("\n\n(t.deftest", start)
        suite.write_text(source[:start] + (HERE / "branch-local.kvist.in").read_text() + source[end:])
        check(work, env, compiler, SUITE, "branch-local", 2)
        check_publication(work, env, compiler)
        suite.write_text(source)
        check(work, env, compiler, SUITE, "shared", 2)


if __name__ == "__main__":
    main()
