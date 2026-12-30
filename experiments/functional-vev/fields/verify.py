"""Compare direct and higher-order field reads in an isolated Vev consumer."""

import argparse
import csv
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
VEV = "9c8d8b907440ad1a1b011e103163d4608be46e74"


def stage(work, repo):
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1")
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(name, None)
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV,
                                       "experiments/functional/vev"], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
    app = work / "experiments/functional"
    fields = app / "fields"
    fields.mkdir()
    shutil.copy(HERE / "main.kvist", fields)
    shutil.copytree(HERE / "billing", fields / "billing")
    shutil.copytree(ROOT / "experiments/core-foundations/lookup-methods/policy", fields / "policy")
    return app


def verify(work, app, compiler, library):
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache"),
               TMPDIR=str(work), PWD=str(app))

    def run(*args, rejection=None):
        result = subprocess.run(args, cwd=app, env=env, capture_output=True, text=True, timeout=300)
        log = result.stdout + result.stderr
        if rejection:
            if result.returncode != 1 or rejection not in log:
                raise RuntimeError(f"Expected {rejection!r}\n{log[:2000]}")
        elif (result.returncode or "Finished 5 tests in " not in log
              or "All tests were successful" not in log or "Memory tracking is enabled" not in log
              or any(mark in log for mark in ("warning[KVO", "+++ leak", "+++ bad free", "[WARN "))):
            raise RuntimeError(f"Expected five clean tracked tests\n{log[:2000]}")

    generated = work / "fields.odin"
    run(compiler, "test", "fields/main.kvist", "--track-memory", "--ownership-audit",
        "--generated", generated)
    source = generated.read_text()
    for reader in ("read_days", "read_active"):
        if not re.search(rf"policy__get_or\(\w+\.b__{reader},", source):
            raise RuntimeError(f"Missing static callback for {reader}")
    if "or_else (default_days(&calls))" not in source or "b__read_at(" in source:
        raise RuntimeError("Check conditional defaults and concrete readers")
    # Both into and transduce must call the adapters for their own source.
    for receiver, mapper in (("terms", "term_days"), ("draft", "draft_days")):
        predicate = f"b__eligible_{receiver}_p"
        if source.count(f".{predicate}(kvist_item)") != 2 or source.count(f".b__{mapper}(kvist_item)") != 2:
            raise RuntimeError(f"Expected direct predicate and mapper calls on {receiver}")
        if not re.search(rf"count_if\w*\(\w+\.{predicate},", source):
            raise RuntimeError(f"Missing static count-if predicate for {receiver}")
    if "b__eligible_p(" in source or "b__days(" in source:
        raise RuntimeError("Expected concrete implementations in the saved transform")
    run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'speed'}")
    print("Five tracked tests passed in debug and optimized builds with concrete field readers.")

    # The saved transform is one source location with two concrete users.
    # Edit only the imported adapter, preserving file size and timestamps.
    billing = app / "fields/billing/billing.kvist"
    previous = billing.read_text()
    stamp = billing.stat()
    line = next(i for i, text in enumerate((app / "fields/main.kvist").read_text().splitlines(), 1)
                if text.startswith("(def selected-days "))
    for mapper in ("draft-days", "draft-term", "draft-days"):
        billing.write_text(previous.replace("draft-days", mapper))
        if billing.stat().st_size != stamp.st_size:
            raise RuntimeError("Expected a same-size edit")
        os.utime(billing, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        calls = subprocess.check_output([compiler, "lifetimes", "fields/main.kvist", "--calls"],
                                        cwd=app, env=env, text=True, timeout=180)
        selected = sorted((row["call"], row["declaration"])
                          for row in csv.DictReader(calls.splitlines(), delimiter="\t")
                          if row["kind"] == "selected" and int(row["line"]) == line)
        expected = [("b.days", mapper), ("b.days", "term-days"),
                    ("b.eligible?", "eligible-draft?"), ("b.eligible?", "eligible-terms?")]
        if selected != expected:
            raise RuntimeError(f"Unexpected targets for selected-days: {selected}")
        subprocess.run([compiler, "compile", "fields/main.kvist", "--packages", "-o", generated],
                       cwd=app, env=env, check=True, timeout=180)
        if generated.read_text().count(f".b__{mapper.replace('-', '_')}(kvist_item)") != 2:
            raise RuntimeError("The generated program and the call report disagree")
    print("The saved transform and call report followed an imported adapter edit and restoration.")

    # Give the predicate a numeric fallback for a boolean field, in the temporary copy only.
    main = app / "fields/main.kvist"
    main.write_text(main.read_text().replace("b.active e false", "b.active e 14"))
    run(compiler, "check", "fields/main.kvist", rejection="read-at result 1 expected int, got bool")
    print("The compiler rejected an integer fallback for a boolean field.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path, help="local Vev checkout containing the pin")
    parser.add_argument("--compiler", type=Path, help="reuse a candidate instead of building standard Kvist")
    parser.add_argument("--library", type=Path, default=ROOT / "src/kvist", help="matching Kvist package root")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-vev-fields-") as tmp:
        work = Path(tmp).resolve()
        app = stage(work, args.vev.resolve())
        compiler = args.compiler.resolve() if args.compiler else work / "kvist"
        if not args.compiler:
            subprocess.run(["odin", "build", "src/cli/kvist", "-warnings-as-errors",
                            "-thread-count:3", f"-out:{compiler}"], cwd=ROOT, check=True)
        print(f"Vev {VEV} with {compiler}")
        verify(work, app, compiler, args.library.resolve())


if __name__ == "__main__":
    main()
