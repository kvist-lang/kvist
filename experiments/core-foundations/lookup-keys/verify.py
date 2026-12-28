"""Check one generic lookup algorithm with two independent key types."""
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


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is not None:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    tests = work / "tests.odin"
    run(compiler, "test", HERE / "main.kvist", "--ownership-audit", "--track-memory",
        "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Tracked debug and optimized tests passed for two keys and two receiver types.")

    for package in ("query", "catalog", "app"):
        shutil.copytree(HERE / package, work / package)
    app = work / "app/main.kvist"
    source = app.read_text()
    output = work / "probe.odin"
    report = run(compiler, "lifetimes", app, "--calls")
    calls = list(csv.DictReader(report.splitlines(), delimiter="\t"))
    selected = [row for row in calls if row["kind"] == "selected"]
    assert [(r["call"], r["declaration"], r["detail"]) for r in selected] == [
        ("q.at", "at-index", ""),
        ("q.by-sku", "find-sku", ""),
        ("q.by-sku", "find-sku", "Lookup.by-sku"),
        ("q.at", "at-index", "Lookup.at"),
        ("q.by-sku", "find-sku", "Lookup.by-sku"),
    ], selected
    assert all(Path(r["target_file"]).resolve() == work / "catalog/catalog.kvist" for r in selected)
    wrappers = [r["symbol"] for r in calls if r["call"] == "q.get-or" and r["kind"] == "direct"]
    assert len(set(wrappers)) == len(wrappers) == 2, wrappers

    # Each edit must point to the supplied key in the caller. Keep the
    # generic fallback valid so only the operation can reject a wrong key.
    cases = [
        ("q.at empty ", "0", "(q.SKU 1)", "at argument 2 (index) expected int, got SKU"),
        ("q.by-sku empty ", "(q.SKU 1)", "0", "by-sku argument 2 (key) expected SKU, got int"),
        ("q.get-or q.by-sku empty ", "(q.SKU 2)", "0", "by-sku argument 2 (key) expected SKU, got int"),
        ("q.get-or q.at stock ", "1", "(q.SKU 1)", "at argument 2 (index) expected int, got SKU"),
        ("q.resolve stock ", "(q.SKU 5)", "0", "resolve argument 2 (key) expected SKU, got int"),
        ("q.score-by q.by-sku units stock ", "(q.SKU 1)", "0", "by-sku argument 2 (key) expected SKU, got int"),
    ]
    for flags in ((), ("--packages",)):
        for cold in (False, True):
            for prefix, valid, bad, message in cases:
                before, matched, after = source.partition(prefix + valid)
                assert matched, (prefix, valid)
                app.write_text(before + prefix + bad + after)
                line = before.count("\n") + 1
                column = len(before.split("\n")[-1] + prefix) + 1
                run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output,
                    cold=cold, error=f"main.kvist:{line}:{column}: {message}")
            app.write_text(source)
            run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output, cold=cold)
            code = output.read_text()
            for symbol, callback in zip(wrappers, selected[2:4]):
                assert re.search(rf"{symbol}\((?:\w+\.)?{callback['symbol']},", code), symbol
            assert code.count(":: proc($read: proc(") == 3
            assert run("odin", "run", output, "-file", "-warnings-as-errors") == "0 false 0 false -1 3 8 true 8 true"
    print("Flat and packaged callers selected the inspected adapters and rejected six wrong keys at their source.")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O so assertions are enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-lookup-keys-") as tmp:
        verify(Path(tmp).resolve(), args.compiler.resolve() if args.compiler else None)
