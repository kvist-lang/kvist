"""Verify enum coverage in a temporary copy, including a warm build and a live REPL."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def check_repl(work, run):
    context = work / "live/main.kvist"
    context.parent.mkdir()
    context.write_text("""(package main)
(defenum State [Ready Done])
(defn label [state: State] -> int (case state .Ready 1 .Done 2))
""", encoding="utf-8")
    edit = "(defenum State [Ready Done Paused])"
    fixed = edit + "\n(defn label [state: State] -> int (case state .Ready 1 .Done 2 .Paused 3))"
    show = "(println (label .Done))"
    requests = [show, edit, show, fixed, "(println (label .Paused))"]
    stdin = "".join(json.dumps(dict(id=str(i), op="eval", source=s)) + "\n" for i, s in enumerate(requests))
    reply = run("repl", context, "--protocol", "jsonl", stdin=stdin)
    events = [json.loads(line) for line in reply.stdout.splitlines()]
    complete = [(e["id"], e["success"]) for e in events if e["kind"] == "complete"]
    if complete != [(str(i), i != 1) for i in range(len(requests))]:
        raise RuntimeError(f"unexpected completions {complete}")
    errors = [d for e in events if e["kind"] == "diagnostics" and e["id"] == "1" for d in e["diagnostics"]]
    if len(errors) != 1 or "missing .Paused" not in errors[0]["message"] or errors[0]["line"] != 3:
        raise RuntimeError(f"unexpected diagnostic {errors}")
    output = "".join(e["text"] for e in events if e["kind"] == "stream-output")
    if output.splitlines() != ["2", "2", "3"]:
        raise RuntimeError(f"unexpected values after enum redefinition {output!r}")


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                        "-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=true"],
                       env=env, cwd=ROOT, check=True, timeout=180)

    def run(*args, stdin=None, failure=None):
        p = subprocess.run([compiler, *args], env=env, cwd=work, text=True,
                           input=stdin, capture_output=True, timeout=180)
        if (p.returncode != 0) != bool(failure) or (failure and failure not in p.stderr):
            raise RuntimeError(f"{args}: {p.stdout}{p.stderr}")
        return p

    src = work / "suite/main.kvist"
    model = src.parent / "model/model.kvist"
    src.parent.mkdir()
    shutil.copyfile(HERE / "main.kvist", src)
    shutil.copytree(HERE / "model", model.parent)
    original = model.read_text(encoding="utf-8")
    stamp = model.stat()

    def replace(variants):
        model.write_text(original.replace("Done]", variants + "]"), encoding="utf-8")
        os.utime(model, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    def test(cache=None, failure=None):
        p = run("test", src, "--explain-cache", "--track-memory", "--ownership-audit", failure=failure)
        if cache:
            log = p.stdout + p.stderr
            if any(s not in log for s in ("cache: " + cache, "Finished 4 tests", "Memory tracking is enabled")):
                raise RuntimeError(log)
            if "warning[KVO" in log:
                raise RuntimeError(log)

    test("miss")
    test("hit")
    replace("Gone")
    test(failure="unknown case variant .Done for model.Status")
    replace("Done Cancelled Held")
    test(failure="non-exhaustive case for model.Status, missing .Cancelled, .Held")
    replace("Done")
    test("hit")
    print("Four tracked tests passed. Renamed and additional variants invalidated a warm build.")
    check_repl(work, run)
    print("A rejected enum redefinition kept the old result. Editing both definitions succeeded.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-enum-") as temp:
        verify(Path(temp).resolve(), args.compiler)
