"""Check native key state, package invalidation and cleanups on early stop."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, compiler, stock):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is None:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        elif not result.returncode or error not in result.stderr:
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    output = work / "tests.odin"
    run(compiler, "test", HERE / "main.kvist", "--track-memory", "--ownership-audit",
        "--generated", output)
    run("odin", "test", output, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Native and structural keys passed tracked debug and optimized tests.")

    (work / "rules").mkdir()
    (work / "client").mkdir()
    rules = work / "rules/rules.kvist"
    client = work / "client/main.kvist"
    source = """(package rules)
(defstruct Event [lane: int zone: int note: string])
(def representatives (distinct-by .lane))
"""
    rules.write_text(source)
    metadata = rules.stat()
    client.write_text("""(package main)
(import rules "../rules")
(defn main []
  (let [xs ([]rules.Event [(rules.Event 7 1 "a") (rules.Event 7 2 "b") (rules.Event 3 2 "c")])
        chosen (into [dynamic]rules.Event rules.representatives xs)]
    (println (len chosen) chosen[0].note chosen[1].note)))
""")
    app = work / "app.odin"
    if stock:
        run(stock, "compile", client, "-o", app, error="distinct-by transform currently expects Data items")
    run(compiler, "compile", client, "--ownership-audit", "-o", app)
    generated = app.read_text()
    assert generated.count("make(map[int]bool)") == 1
    assert generated.count("defer delete(kvist_xform_") == 1
    assert "kvist_data_slice_contains" not in generated
    for field, expected in (("lane", "2 a c"), ("zone", "2 a b"), ("note", None), ("lane", "2 a c")):
        rules.write_text(source.replace(".lane", "." + field))
        os.utime(rules, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", client, "--packages", "--ownership-audit", "-o", app,
                cold=cold, error="distinct-by needs a plain value key, got string" if expected is None else None)
            if expected is not None:
                actual = run("odin", "run", app, "-file", "-warnings-as-errors")
                assert actual == expected, (actual, expected, cold)
    print("Cached imports followed changed selectors, rejected a borrowed key and recovered after repair.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    parser.add_argument("--stock", type=lambda path: Path(path).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-native-keys-") as folder:
        verify(Path(folder), args.compiler, args.stock)
