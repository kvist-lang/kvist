"""Exercise the opt-in Comparable contract and its separately imported adapter."""
import argparse
import csv
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
IMPORTS = """(package main)
(import model "../../model")
(import ops "../ops")
(import versions "../versions")
"""
APP = IMPORTS + """(defn main []
  (let [a (model.Version 1 9 0)
        b (model.Version 2 0 0)
        [lo hi] (ops.ordered-pair b a)
        newest (ops.later a b)]
    (println (ops.compare a b) (ops.ordered? a b) lo.major hi.major newest.major)))
"""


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

    tests = work / "tests.odin"
    run(compiler, "test", HERE / "tests/main.kvist", "--track-memory", "--ownership-audit",
        "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
        "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        "-out:" + str(work / "optimized"))
    print("Ordering laws and stable ties passed in both tracked builds.")

    shutil.copytree(HERE.parent / "model", work / "model")
    trial = work / "ordering"
    for name in ("ops", "versions"):
        shutil.copytree(HERE / name, trial / name)
    app = trial / "app/main.kvist"
    app.parent.mkdir()
    app.write_text(APP)
    adapter = trial / "versions/versions.kvist"
    original = adapter.read_text()
    metadata = adapter.stat()
    output = work / "app.odin"

    run(compiler, "compile", app, "--ownership-audit", "-o", output)
    code = output.read_text()
    report = run(compiler, "lifetimes", app, "--calls")
    calls = {row["call"]: row for row in csv.DictReader(report.splitlines(), delimiter="\t") if row["kind"] in ("direct", "selected")}
    selected = calls["ops.compare"]
    assert selected["kind"] == "selected" and selected["declaration"] == "compare-versions", selected
    assert selected["target_file"].endswith("versions/versions.kvist"), selected
    for op in ("ordered-pair", "ordered?", "later"):
        row = calls["ops." + op]
        assert row["kind"] == "direct" and row["declaration"] == op, row
        assert row["symbol"] + " :: proc(a, b: model__Version)" in code, row
    # main, ordered? and later call the adapter. ordered-pair delegates to ordered?.
    assert code.count(selected["symbol"] + "(a, b)") == 3, code
    assert calls["ops.ordered?"]["symbol"] + "(a, b)" in code
    assert "ops__compare(" not in code
    print("Inspection agrees with concrete Version calls in generated Odin.")

    def compile_packages(cold, error=None):
        run(compiler, "compile", app, "--packages", "--ownership-audit", "-o", output,
            cold=cold, error=error)

    for sign in ("-1", "-9"):
        adapter.write_text(original.replace("(< a.major b.major) -1", "(< a.major b.major) " + sign))
        os.utime(adapter, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
        for cold in (False, False, True):
            compile_packages(cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors")
            assert actual == sign + " true 1 2 2", (actual, sign, cold)
    print("Warm and cold packages agree after a same-size comparison body edit.")

    def reject(source, error, implementation=original):
        app.write_text(source)
        adapter.write_text(implementation)
        for cold in (False, True):
            compile_packages(cold, error)

    simple = IMPORTS + """(defn main []
  (let [a (model.Version 1 0 0) b (model.Version 2 0 0)]
    (println (ops.compare a b))))
"""
    reject(simple.replace('(import versions "../versions")', ""),
           "no implementation of compare for Version")
    (trial / "other").mkdir()
    (trial / "other/other.kvist").write_text(original.replace("(package versions)", "(package other)"))
    reject(simple.replace("(defn main", '(import other "../other")\n(defn main'),
           "duplicate adoption of Comparable for Version")
    reject(simple, "argument 2 must be Version", original.replace("b: model.Version", "b: int"))
    reject(simple, "operation must return int", original.replace("-> int", "-> bool"))
    for op in ("compare", "later", "ordered?", "ordered-pair"):
        reject(simple.replace("ops.compare a b", "ops." + op + " a 7"),
               "argument 2 must match argument 1, expected Version, got int")
    print("Missing, conflicting and invalid adapters and mixed arguments failed in Kvist.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda name: Path(name).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-ordering-") as directory:
        verify(Path(directory), args.compiler)
