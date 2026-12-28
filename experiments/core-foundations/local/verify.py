"""Check lexical composition after package edits and interactive replacement."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))

    def run(*args, cold=False, stdin=None):
        p = subprocess.run(args, cwd=work, text=True, capture_output=True,
                           env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env,
                           input=stdin, timeout=180)
        if p.returncode:
            raise RuntimeError(p.stdout + p.stderr)
        return p.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    run(compiler, "test", HERE / "main.kvist", "--track-memory", "--ownership-audit")
    shutil.copytree(HERE.parent / "functions", work / "functions")
    for name in ("lib", "app"):
        (work / name).mkdir()

    lib = work / "lib/lib.kvist"
    client = work / "app/main.kvist"
    original = """(package lib)
(import "../functions" :refer [comp])
(defn add [x: int] -> int (+ x 1))
(defn twice [x: int] -> int (* x 2))
(defn sum [xs: []int] -> int
  (let [score (comp twice add)]
    (transduce (map score) + 0 xs)))
"""
    lib.write_text(original)
    stat = lib.stat()
    client.write_text("""(package main)
(import "../functions" :refer [comp])
(import lib "../lib")
(defn main [] (println (lib.sum ([]int [1 2 3]))))
""")
    output = work / "app.odin"
    for scale, expected in ((2, "18"), (3, "27"), (2, "18")):
        lib.write_text(original.replace("(* x 2)", f"(* x {scale})"))
        os.utime(lib, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", client, "--packages", "--ownership-audit", "-o", output, cold=cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
            assert actual == expected, (scale, cold, actual)
    print("Cached and uncached callers followed a local rule across imported edits.")

    forms = [
        "(defn local [x: int] -> int (let [score (comp lib.twice lib.add)] (score x)))",
        "(local 2)",
        "(defn local [x: int] -> int (let [score (comp lib.add lib.twice)] (score x)))",
        "(local 2)",
        "(defn local [x: int] -> int (let [score (comp lib.twice unknown)] (score x)))",
        "(local 2)",
        "(let [score (comp lib.twice lib.add)] (score 2))",
        "(let [score (comp local lib.add)] (score 2))",
    ]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                       for i, f in enumerate(forms))
    lines = run(compiler, "repl", client, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in lines.splitlines()]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    done = [e for e in events if e["kind"] == "complete"]
    assert [e["success"] for e in done] == [i != 4 for i in range(len(forms))], done
    assert values == ["6", "5", "5", "6", "7"], values
    print("Interactive expressions used imported and retained procedures after a rejected edit.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        verify(Path(directory), options.compiler.resolve() if options.compiler else None)
