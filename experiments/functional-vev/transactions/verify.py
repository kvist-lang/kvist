"""Run the unmodified Vev transaction tests, then remove their two workarounds."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "72fb0494febac137dfdd89c7121533f2238124da"
SUITE = Path("experiments/functional/api-trials/transactions/main.kvist")


def check(work, compiler, env, variant):
    result = subprocess.run(
        [compiler, "test", SUITE, "--ownership-audit", "--track-memory",
         "--generated", work / "transactions.odin"],
        cwd=work, env=env, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    if (result.returncode or "Finished 8 tests in " not in log
            or "All tests were successful" not in log or "Memory tracking is enabled" not in log
            or any(s in log for s in ("[WARN ", "+++ leak", "+++ bad free", "warning["))):
        raise RuntimeError(f"{variant} failed\n{log[:4000]}")
    print(f"{variant} passed all eight tracked tests")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-transactions-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(
            ["git", "-C", args.vev.resolve(), "archive", VEV, "experiments/functional"], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        compiler = args.compiler.resolve()
        print(f"Vev {VEV}")
        check(work, compiler, env, "Original")
        path = work / SUITE
        original = path.read_text()
        dynamic = original.replace("[2]v.Change", "[dynamic]v.Change")
        named = dynamic.replace("(defn exchange", "(def Tx (dynamic v.Change))\n\n(defn exchange")
        named = named.replace("-> [dynamic]v.Change", "-> Tx")
        if dynamic == original or named.count("-> Tx") != 3:
            raise RuntimeError("Unexpected Vev declarations")
        for label, source in (("Dynamic contributions", dynamic), ("Tx return types", named),
                              ("Restored original", original)):
            path.write_text(source)
            check(work, compiler, env, label)


if __name__ == "__main__":
    main()
