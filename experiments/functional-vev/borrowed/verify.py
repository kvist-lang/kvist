"""Run the invoice consumer in a temporary archive of Vev."""

import argparse
import os
from pathlib import Path
import re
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
    for source in ("main.kvist", "snapshot.kvist"):
        shutil.copy(HERE / source, app / "borrowed")
    shutil.copytree(HERE / "projection", app / "borrowed/projection")
    return app


def check_borrows(app, compiler, env):
    # Keep the invalid uses outside the test package. No binary runs them.
    source = Path("invalid/main.kvist")
    (app / source.parent).mkdir()
    code = (HERE / "escape.kvist.in").read_text()
    (app / source).write_text(code)
    expected = {str(n) for n, line in enumerate(code.splitlines(), 1) if ";; expired" in line}
    output = app / "invalid.odin"
    for mode, flag in (("compile", "-o"), ("check", "--generated")):
        result = subprocess.run([compiler, mode, source, "--ownership-audit", flag, output],
                                cwd=app, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        warnings = re.findall(r"invalid/main\.kvist:(\d+):\d+: warning\[KVO005/", log)
        if (result.returncode or set(warnings) != expected or log.count("warning[") != len(expected)
                or "delete(view)" in output.read_text()):
            raise RuntimeError(f"Unexpected borrow diagnostics in {mode}\n{log[:4000]}")
        print(f"{mode} caught the expired email through both readers and the expired fallback")

    # Try the real database overload under Vev's existing Scalar contract.
    # Database lifetime cannot be proved from an unchanged string field.
    fields = app / "fields/fields.kvist"
    with fields.open("a") as file:
        file.write("""
(defn- read-text [a: Text e: v.Entity] -> [value: string present: bool]
  (get e a))
(extend-type Text Scalar (read-at read-text))
""")
    result = subprocess.run([compiler, "compile", source, "-o", output], cwd=app,
                            env=env, capture_output=True, text=True, timeout=180)
    if result.returncode <= 0 or "invalid implementation read_text of read-at: associated text" not in result.stderr:
        raise RuntimeError(f"Expected an unproven text origin for the DB reader\n{result.stderr[:2000]}")
    print("The direct database reader still needs its concrete overload")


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
            if (result.returncode or "Finished 4 tests in " not in log or "All tests were successful" not in log
                    or "Memory tracking is enabled" not in log
                    or any(mark in log for mark in ("+++ leak", "+++ bad free", "[WARN "))):
                raise RuntimeError(f"Expected four tracked tests in {mode}\n{log[:4000]}")
            if mode == "debug":
                code = generated.read_text()
                for call in ("if ready_p(kvist_item)", "row_days(kvist_item)", "(ready_p, rows)",
                             "p__destination(row, present)", "p__amount(row, present)"):
                    if call not in code:
                        raise RuntimeError(f"Missing concrete row adapter in generated Odin: {call}")
            print(f"{mode}: 4 tracked tests passed, {len(warnings)} known page warning(s), "
                  "0 allocations for borrowed updates, 3 copies with 2 retained, "
                  "failed replacement preserved both entries, 0 leaked bytes")
        check_borrows(app, compiler, env)


if __name__ == "__main__":
    main()
