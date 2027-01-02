"""Run the unmodified Vev transaction tests, then remove their two workarounds."""

import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "72fb0494febac137dfdd89c7121533f2238124da"
SUITE = Path("experiments/functional/api-trials/transactions/main.kvist")


def check(work, compiler, env, variant, count=8, suite=SUITE):
    result = subprocess.run(
        [compiler, "test", suite, "--ownership-audit", "--track-memory",
         "--generated", work / "transactions.odin"],
        cwd=work, env=env, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    if (result.returncode or f"Finished {count} tests in " not in log
            or "All tests were successful" not in log or "Memory tracking is enabled" not in log
            or any(s in log for s in ("[WARN ", "+++ leak", "+++ bad free", "warning["))):
        raise RuntimeError(f"{variant} failed\n{log[:4000]}")
    print(f"{variant} passed all {count} tracked tests")


@contextmanager
def snapshot(revision, description, *additional_paths):
    parser = argparse.ArgumentParser(description=description)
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
            ["git", "-C", args.vev.resolve(), "archive", revision, "experiments/functional", *additional_paths], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {revision}")
        yield work, args.compiler.resolve(), env


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        check(work, compiler, env, "Original")
        path = work / SUITE
        original = path.read_text()
        dynamic = original.replace("[2]v.Change", "[dynamic]v.Change")
        named = dynamic.replace("(defn exchange", "(def Tx (dynamic v.Change))\n\n(defn exchange")
        named = named.replace("-> [dynamic]v.Change", "-> Tx")
        if dynamic == original or named.count("-> Tx") != 3:
            raise RuntimeError("Unexpected Vev declarations")
        for label, source in (("Dynamic contributions", dynamic), ("Tx return types", named)):
            path.write_text(source)
            check(work, compiler, env, label)

        # Export the alias from the defining package. Exercise the macro,
        # conj, and the consumer's into destination across the same cache.
        package = path.parent.parent / "named/tx.kvist"
        declarations = package.read_text()
        exported = declarations.replace("(defmacro change", "(def Tx (dynamic Change))\n\n(defmacro change")
        exported = exported.replace("[dynamic]Change", "Tx")
        begin = original.index("(defn deactivate")
        end = original.index("(t.deftest", begin)
        consumer = (original[:begin] + "(defn deactivate [id: int] -> v.Tx\n"
                    "  (v.tx [id u.active false] (v.clear id u.name)))\n\n" + original[end:])
        package.write_text(exported)
        path.write_text(consumer.replace("[dynamic]v.Change", "v.Tx"))
        check(work, compiler, env, "Exported v.Tx and v.tx macro")
        package.write_text(declarations)
        path.write_text(original)
        check(work, compiler, env, "Restored original")


if __name__ == "__main__":
    main()
