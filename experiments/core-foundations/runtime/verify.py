"""Check when local partial and constantly bindings evaluate their inputs."""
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
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, stdin=None, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env,
                                input=stdin)
        if error is not None:
            assert result.returncode and error in result.stderr, (args, result.stderr)
            return
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    generated = work / "tests.odin"
    run(compiler, "test", HERE / "main.kvist", "--ownership-audit", "--track-memory",
        "--generated", generated)
    run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Both tracked builds preserved evaluation order and captured values.")

    probe = work / "probe"
    probe.mkdir()
    shutil.copy(HERE / "score/main.odin", probe)
    run(compiler, "compile", HERE / "score/score.kvist", "--ownership-audit",
        "-o", probe / "score.odin")
    for flags in ((), ("-o:speed",)):
        measured = run("odin", "run", probe, "-warnings-as-errors", *flags,
                       "-out:" + str(work / "score")).strip()
        assert measured == "250000 0 0", measured
    print("10,000 scores totaled 250,000 with no default or temporary allocations.")

    shutil.copytree(HERE.parent / "functions", work / "functions")
    for name in ("lib", "app"):
        (work / name).mkdir()
    lib = work / "lib/lib.kvist"
    client = work / "app/main.kvist"
    original = """(package lib)
(import "../functions" :refer [partial constantly])
(defn below? [limit: int x: int] -> bool (< x limit))
(defn cutoff [] -> int 3)
(defn weight [n: int] -> int (* n 2))
(defn total [xs: []int] -> int
  (let [keep? (partial below? (cutoff))
        points (constantly (weight 3))
        rule (comp (filter keep?) (map points))]
    (transduce rule + 0 xs)))
"""
    lib.write_text(original)
    stat = lib.stat()
    client.write_text("""(package main)
(import "../functions" :refer [partial constantly])
(import lib "../lib")
(defn main [] (println (lib.total ([]int [1 2 3 4]))))
""")
    output = work / "app.odin"
    for limit, expected in ((3, "12"), (5, "24"), (3, "12")):
        lib.write_text(original.replace("-> int 3)", f"-> int {limit})"))
        os.utime(lib, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", client, "--packages", "--ownership-audit", "-o", output, cold=cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
            assert actual == expected, (limit, cold, actual)
    print("Cached and uncached consumers followed a same-size edit and restoration.")

    prelude = """(package main)
(import "../functions" :refer [partial constantly])
(import lib "../lib")
(defn forward [p: (fn [x: int] -> int)] -> (fn [x: int] -> int) p)
(defn main [] (println 0))
"""
    escape = "a captured local rule cannot escape"
    scalar = "local rule needs a known numeric or boolean value"
    for result, bindings, expr, message in (
        ("int", "x true f (partial lib.below? x)", "0", "partial expects int but received bool"),
        ("int", 'x "hello" f (constantly x)', "0", scalar),
        ("int", "x 1 f (constantly (addr x))", "0", scalar),
        ("int", "x ([]int [1]) f (constantly x)", "0", scalar),
        ("int", "x '[1] f (constantly x)", "0", scalar),
        ("int", "f (constantly (lib.cutoff))", "(f)", "f expects one argument"),
        ("bool", "f (partial lib.below? (lib.cutoff))", "(f 1 2)", "f expects one argument"),
        ("(fn [x: int] -> bool)", "f (partial lib.below? (lib.cutoff))", "f", escape),
        ("(fn [x: int] -> int)", "f (constantly (lib.cutoff))", "f", escape),
        ("int", "f (constantly (lib.cutoff)) g f", "(g 1)", escape),
        ("int", "f (constantly (lib.cutoff)) g (fn [x: int] -> int (f x))", "(g 1)", escape),
        ("int", "f (constantly (lib.cutoff)) g (forward f)", "(g 1)", "callback parameter p may escape"),
    ):
        client.write_text(prelude + f"(defn invalid [] -> {result} (let [{bindings}] {expr}))\n")
        run(compiler, "compile", client, "--ownership-audit", "-o", output, error=message)
    print("Kvist rejected incompatible captures, wrong arities and escaping rules.")
    client.write_text(prelude)
    definition = """(defn score [limit: int] -> int
  (let [keep? (partial lib.below? limit)
        points (constantly (lib.weight limit))]
    (transduce (comp (filter keep?) (map points)) + 0 ([]int [1 2 3 4]))))"""
    forms = [
        definition,
        "(score 3)",
        definition.replace("(lib.weight limit)", "(lib.weight (+ limit 1))"),
        "(score 3)",
        definition.replace("lib.below? limit", "lib.below? true"),
        "(score 3)",
        "(let [points (constantly (score 3))] (points 0))",
        "(let [keep? (partial lib.below? (lib.cutoff))] (if (keep? 2) 1 0))",
    ]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                       for i, f in enumerate(forms))
    lines = run(compiler, "repl", client, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in lines.splitlines()]
    done = [e for e in events if e["kind"] == "complete"]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    assert [e["success"] for e in done] == [i != 4 for i in range(len(forms))], events
    assert values == ["12", "16", "16", "16", "1"], values
    print("Interactive calls used the last successful definition after a rejected edit.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        verify(Path(directory), args.compiler.resolve() if args.compiler else None)
