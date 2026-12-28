"""Exercise associated lookup results across receiver types and package edits."""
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
    print("Associated results, fallbacks, try and overloads passed tracked debug and optimized tests.")

    for package in ("query", "catalog", "app"):
        shutil.copytree(HERE / package, work / package)
    app = work / "app/main.kvist"
    catalog = work / "catalog/catalog.kvist"
    output = work / "probe.odin"
    source = catalog.read_text()
    stamp = catalog.stat()
    report = run(compiler, "lifetimes", app, "--calls")
    calls = list(csv.DictReader(report.splitlines(), delimiter="\t"))
    direct, = (row for row in calls if row["call"] == "q.lookup" and row["kind"] == "selected")
    assert direct["kind"] == "selected" and direct["declaration"] == "count-at", direct
    assert Path(direct["target_file"]).resolve() == catalog, direct
    relays = [row["symbol"] for row in calls if row["call"] == "q.relay" and row["kind"] == "direct"]
    assert len(relays) == len(set(relays)) == 2, relays
    adapters = [r for r in calls if r["call"] == "q.relay" and r["kind"] == "implementation"]
    assert [r["declaration"] for r in adapters] == ["count-at", "by-sku"], adapters
    assert all(r["detail"] == "q.relay -> forward -> Lookup.lookup" for r in adapters), adapters

    # The empty receiver can never yield an element. Only its adapter's
    # signature tells the consumer which value type to use after an edit.
    for flags in ((), ("--packages",)):
        for item in ("int", "i64", "Data", "int"):
            changed = source.replace("items: []int", f"items: []{item}").replace("n: int valid:", f"n: {item} valid:")
            assert changed.count(f"n: {item} valid:") == 1
            if item == "i64":
                assert len(source) == len(changed) and source != changed
            catalog.write_text(changed)
            os.utime(catalog, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            for cold in (False, False, True):
                error = "associated result 1 (value) must be a concrete plain value" if item == "Data" else None
                run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output,
                    cold=cold, error=error)
                if error:
                    continue
                code = output.read_text()
                assert all(symbol + "(" in code for symbol in relays)
                assert re.search(r"__relay__kvist_mapping_\d+ :: proc\(xs: .*__Counts, key: int\) -> \(value: "
                                 + item + r", found: bool\)", code)
                assert re.search(r"__relay__kvist_mapping_\d+ :: proc\(xs: .*__Stock, key: int\) -> \(value: .*__Product, found: bool\)", code)
                assert run("odin", "run", output, "-file", "-warnings-as-errors") == "0 false 0 false 5 true"
    print("Flat and packaged callers followed an empty receiver's type changes, rejection and recovery.")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O so assertions are enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-lookup-") as tmp:
        verify(Path(tmp).resolve(), args.compiler.resolve() if args.compiler else None)
