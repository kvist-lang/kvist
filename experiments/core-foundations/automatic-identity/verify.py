"""Compare explicit and automatic identity without changing the installed library."""
import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, projects):
    installed = work / "kvist"
    shutil.copytree(ROOT / "src/kvist", installed)
    candidate = installed / "coll/identity.kvist"
    shutil.copy(HERE / "identity.kvist", candidate)
    env = dict(os.environ, KVIST_ROOT=str(installed), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, stdin=None, cwd=work):
        result = subprocess.run(args, cwd=cwd, text=True, capture_output=True, input=stdin,
                                timeout=180, env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if result.returncode:
            raise RuntimeError(f"{args}\n{result.stdout}\n{result.stderr[-2000:]}")
        return result.stdout

    baseline, trial = work / "explicit", work / "automatic"
    for compiler in (baseline, trial):
        flags = ["-define:KVIST_EXPERIMENTAL_CORE_IDENTITY=true"] if compiler == trial else []
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", *flags, "-out:" + str(compiler))

    generated = work / "tests.odin"
    run(trial, "test", HERE / "tests/main.kvist", "--ownership-audit", "--track-memory",
        "--generated", generated)
    run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests-bin"))
    print("Tracked tests passed for borrowed views, managed values, saved steps and quoted queries.")

    for name in ("app", "lib"):
        (work / name).mkdir()
    lib = work / "lib/lib.kvist"
    lib.write_text("""(package lib)
(defn add [n: int] -> int (+ n 1))
(defn identity [n: int] -> int (+ n 10))
""")
    app = work / "app/main.kvist"
    output = work / "program.odin"

    def execute(compiler=trial, packaged=False, cold=False):
        flags = ["--packages"] if packaged else []
        run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output, cold=cold)
        return run("odin", "run", output, "-file", "-warnings-as-errors").strip()

    def locations(compiler):
        rows = run(compiler, "editor-symbols", app, "identity").splitlines()
        return [Path(row[-1]).resolve() for row in (line.split("\t") for line in rows)
                if row[1] == "identity" and row[0] in ("kvist package", "proc")]

    alias = '(import identity "../lib")'
    explicit = '(import "kvist:coll" :as c :refer [identity])'
    local = '(defn identity [n: int] -> int (+ n 2))'
    for imports, owner, expected in (
        (alias, candidate, "8 7 2"),
        ('(import "../lib" :as identity :refer [identity])', lib, "8 17 12"),
        ('(import helper "../lib")' + "\n" + local, app, "8 9 4"),
    ):
        body = """(defn main []
  (let [xs (map identity ([]int [2 3]))]
    (println (identity.add 7) (identity 7) xs[0])))
"""
        if owner == app:
            body = body.replace("identity.add", "helper.add")
        app.write_text(f"(package main)\n{imports}\n{body}")
        assert locations(trial) == [owner.resolve()], locations(trial)
        if owner == candidate:
            assert not locations(baseline)
        for packaged in (False, True):
            assert execute(packaged=packaged) == expected
        if owner == candidate:
            app.write_text(f"(package main)\n{alias}\n{explicit}\n{body}")
        assert execute(baseline) == expected
    print("Direct calls, callbacks and editor lookup agreed on automatic, referred and local identity.")

    # Only the operand names the library. A same-size edit to its body
    # checks that discovery and cached snapshots see that dependency.
    app.write_text("""(package main)
(defn main [] (println (transduce (map identity) + 0 ([]int [1 2 3]))))
""")
    original = candidate.read_text()
    stamp = candidate.stat()
    for delta, expected in ((0, "6"), (1, "9"), (0, "6")):
        candidate.write_text(original.replace("-> T value)", f"-> T (+ value {delta}))"))
        os.utime(candidate, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        for cold in (False, False, True):
            assert execute(packaged=True, cold=cold) == expected
    candidate.write_text(original)
    assert execute() == "6"
    print("An operand-only dependency followed an edit and restoration with a warm and a cold cache.")

    app.write_text(f"(package main)\n{alias}\n(defn main [] (println 0))\n")
    forms = ["(identity 23)", "(defn saved [n: int] -> int (identity n))",
             "(defn identity [x: int] -> int (+ x 1))", "(identity 23)",
             "(defn identity [x: int] -> int (+ x 3))", "(identity 23)",
             "(defn identity [x: int] -> int missing)", "(identity 23)",
             "(saved 23)", "(identity.add 23)"]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=form)) + "\n"
                       for i, form in enumerate(forms))
    events = [json.loads(line) for line in run(trial, "repl", app, "--protocol", "jsonl",
                                               stdin=requests).splitlines()]
    done = [e for e in events if e["kind"] == "complete"]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    assert [e["success"] for e in done] == [i != 6 for i in range(len(forms))], done
    assert values == ["23", "24", "26", "26", "23", "24"], values
    print("REPL definitions kept their original binding through shadowing and a rejected edit.")

    if projects:
        snapshot = runpy.run_path(str(ROOT / "experiments/static-extensions/ro/verify.py"))
        ro = work / "ro"
        ro.mkdir()
        snapshot["snapshot"](projects / "ro/ro-agent-ops", projects / "temporal-sdk-odin", ro)
        for name, call in (("meeting", "identity__short_p("), ("meeting_transport", "identity__reserve(")):
            path = ro / f"src/native_client/{name}.kvist"
            target = ro / f"build/{name}.odin"

            def module(compiler):
                run(compiler, "compile", path, "-o", target, cwd=ro)
                run("odin", "check", target, "-file", "-no-entry-point", cwd=ro)
                return target.read_text()

            before = module(baseline)
            assert module(trial) == before, name
            path.write_text(path.read_text() + "\n(defn automatic-score [n: int] -> int (identity n))\n")
            after = module(trial)
            assert call in after and "kvist_core_coll__identity(n)" in after, name
        print("Both Ro meeting modules kept identical Odin. Added calls coexisted with the package alias.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--projects", type=Path, help="Also check the pinned Ro Agent Ops snapshot.")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        verify(Path(directory), args.projects.resolve() if args.projects else None)
