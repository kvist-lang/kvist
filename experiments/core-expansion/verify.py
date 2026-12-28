"""Check inferred expansion types and same-signature edits of imported callbacks."""
import argparse
import csv
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, error=None):
        result = subprocess.run(args, cwd=ROOT, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is None:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        elif not result.returncode or error not in result.stderr:
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    for name, source in (("standard", HERE / "main.kvist"), ("push", HERE / "push/main.kvist")):
        generated = work / (name + ".odin")
        run(compiler, "test", source, "--track-memory", "--ownership-audit", "--generated", generated)
        if name == "push":
            code = generated.read_text()
            for call in (" := f(kvist_item)", " := kvist_item.values", "project(kvist_capture_1, kvist_item)",
                         "keep_p(kvist_capture_1, kvist_item)", "project(kvist_capture_2, kvist_item)"):
                assert call in code, call
        run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
            "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-out:" + str(work / name))
    print("Expansion and distinct keys passed with memory tracking in debug and optimized builds.")

    shutil.copytree(HERE / "collect", work / "collect")
    (work / "app").mkdir()
    (work / "rows").mkdir()
    app = work / "app/main.kvist"
    rows = work / "rows/rows.kvist"
    output = work / "main.odin"
    app.write_text("""(package main)
(import c "../collect")
(import rows "../rows")
(defn main []
  (let [input ([]rows.Row [(rows.Row ([]int [1 3 5 2]) ([]int [7 8 9 8]))])
        items (c.expand rows.items input)
        unique (c.distinct-by rows.bucket items)]
    (println (len items) (len unique) unique[0] unique[1])))
""")
    body = """(package rows)
(defstruct Row [a: []int b: []int])
(defn items [row: Row] -> []int row.a)
(defn bucket [x: int] -> int (% x 2))
"""
    rows.write_text(body)
    original = rows.stat()
    for column, divisor, expected in (("a", 2, "4 2 1 2"), ("b", 2, "4 2 7 8"),
                                      ("b", 3, "4 3 7 8"), ("a", 3, "4 3 1 3")):
        rows.write_text(body.replace("row.a", "row." + column).replace("% x 2", f"% x {divisor}"))
        os.utime(rows, ns=(original.st_atime_ns, original.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", app, "--packages", "-o", output, cold=cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors")
            assert actual == expected, (actual, expected, cold)
        report = run(compiler, "lifetimes", app, "--calls")
        run(compiler, "compile", app, "-o", output)
        code = output.read_text()
        calls = {r["call"]: r for r in csv.DictReader(report.splitlines(), delimiter="\t")
                 if r["kind"] == "direct"}
        for op in ("expand", "distinct-by"):
            row = calls["c." + op]
            assert row["declaration"] == op and row["symbol"] + "(" in code, row
    print("Flat call targets and warm and cold package results agree after edits to both callbacks.")
    rows.write_text(body.replace("[]int row.a", "int (len row.a)"))
    for cold in (False, True):
        run(compiler, "compile", app, "--packages", "-o", output, cold=cold, error="must return []$U")
    print("A scalar callback failed at the Kvist call in both modes.")

    # Keep both callback signatures fixed while changing their bodies.
    # A forwarded operation must retain its own identity across the call.
    rows.write_text("""(package rows)
(defn- selected [$keep?: (fn [x: int] -> bool) $project: (fn [x: int] -> int) xs: []int] -> int
  (transduce (comp (filter keep?) (map project)) + 0 xs))
(defn via [$p: (fn [x: int] -> bool) $f: (fn [x: int] -> int) xs: []int] -> int
  (selected p f xs))
""")
    client = """(package main)
(import rows "../rows")
(defn main []
  (let [xs ([]int [0 1 2 3]) threshold 1 bias 10]
    (println (rows.via (fn [x: int] -> bool (> x threshold)) (fn [x: int] -> int (+ x bias)) xs)
             (rows.via (fn [x: int] -> bool (<= x threshold)) (fn [x: int] -> int (- bias x)) xs))))
"""
    original = app.stat()
    for op, expected in (("+", "25 19"), ("*", "50 19")):
        app.write_text(client.replace("(+ x bias)", f"({op} x bias)"))
        os.utime(app, ns=(original.st_atime_ns, original.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", app, "--packages", "--ownership-audit", "-o", output, cold=cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors")
            assert actual == expected, (actual, expected, cold)
    print("Two forwarded callbacks kept their distinct bodies in cached and uncached packages.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda name: Path(name).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-expansion-") as path:
        verify(Path(path), args.compiler)
