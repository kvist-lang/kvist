"""Verify closure-free function helpers in a separate package and after edits."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))

    def run(*cmd, error=None):
        result = subprocess.run(cmd, cwd=work, env=env, text=True, capture_output=True, timeout=180)
        if error:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"Expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode:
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
    print("Projection order, static binding and generic constants passed both tracked builds.")

    shutil.copytree(HERE.parent / "functions", work / "functions")
    for name in ("rules", "app"):
        (work / name).mkdir()
    rules = work / "rules/rules.kvist"
    source = work / "app/main.kvist"
    output = work / "app.odin"
    prelude = """(package rules)
(import "../functions" :refer [partial constantly juxt])
(defn- twice [x: int] -> int (* x 2))
(defn- below? [limit: int x: int] -> bool (< x limit))
(defn- flag [x: bool] -> bool x)
(defn- store [x: int] -> Data [x])
(defn- next [] -> int 2)
"""
    original = prelude + """(def small? (partial below? 5))
(def describe (juxt twice small?))
(def points (constantly 3))
"""
    rules.write_text(original)
    stat = rules.stat()
    source.write_text("""(package main)
(import rules "../rules")
(defn twice [n: int] -> int (- 0 n))
(defn main []
  (let [[n ok] (rules.describe 4)
        all (comp (filter rules.small?) (map rules.points))]
    (println n ok (transduce all + 0 ([]int [1 3 4 5])))))
""")
    for limit, expected in ((5, "8 true 9"), (3, "8 false 3"), (5, "8 true 9")):
        rules.write_text(original.replace("below? 5", f"below? {limit}"))
        os.utime(rules, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for flags in ((), ("--packages",)):
            run(compiler, "compile", source, *flags, "--ownership-audit", "-o", output)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
            assert actual == expected, (limit, flags, actual)
    print("Flat and packaged consumers followed a same-size bound argument edit and restoration.")

    for expr, error in (
        ("(juxt twice flag)", "to accept one int"),
        ("(juxt twice store)", "single scalar result"),
        ("(partial below? true)", "partial expects int"),
        ("(partial below? 1 2)", "leave exactly one argument"),
        ("(partial below? (next))", "numeric or boolean literal"),
        ("(constantly (next))", "numeric or boolean literal"),
        ('(constantly "text")', "numeric or boolean literal"),
    ):
        rules.write_text(prelude + f"(def invalid {expr})\n")
        run(compiler, "compile", rules, "--ownership-audit", "-o", output, error=error)
    print("Incompatible projections, managed outputs and unsafe construction failed in Kvist.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        verify(Path(directory), args.compiler.resolve() if args.compiler else None)
