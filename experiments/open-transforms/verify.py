"""Exercise library rules, their generated calls and edits across packages."""

import argparse
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, compiler, stock):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, error=None):
        result = subprocess.run(args, text=True, capture_output=True, cwd=ROOT, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is None and result.returncode:
            raise RuntimeError(f"{args[0]} exited with {result.returncode}\n{result.stdout}{result.stderr}")
        if error and (not result.returncode or error not in result.stderr):
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    if not stock:
        stock = work / "stock"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors", "-out:" + str(stock))

    def tracked(cli, main, name):
        suite = work / (name + ".odin")
        run(cli, "test", main, "--track-memory", "--ownership-audit", "--generated", suite)
        run("odin", "test", suite, "-file", "-warnings-as-errors", "-o:speed",
            "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-out:" + str(work / (name + "-tests")))

    tracked(stock, HERE / "standard/main.kvist", "billing-and-distance")
    # An unchecked collector must never interpret a truncated trip log
    # as ordinary end of input. Use only the public package API here.
    shutil.copytree(HERE / "distance", work / "distance")
    unsupported = work / "unchecked/main.kvist"
    unsupported.parent.mkdir()
    unsupported.write_text(
        '(package main)\n(import distance "../distance")\n'
        '(defn main [] (let [out (into [dynamic]int (distance.trips 50) ([]int [1]))] (println out)))\n')
    run(stock, "compile", unsupported, "--packages", "-o", work / "unchecked.odin",
        error="checked transduce reducer")
    # Reuse the same lifecycle and demand tests in both builds. The root
    # package also has experimental tests which need the extended compiler.
    basic = work / "basic"
    shutil.copytree(HERE / "batch", basic / "batch")
    interval = Path("static-extensions/reduction-only/interval")
    shutil.copytree(HERE.parent / interval, work / interval)
    for name in ("main.kvist", "demand.kvist", "lifecycle.kvist"):
        shutil.copy(HERE / name, basic / name)
    tracked(stock, basic / "main.kvist", "basic")
    tracked(compiler, HERE / "main.kvist", "extended")
    print("Standard and extended library steps passed tracked debug and speed tests.")

    # A global rule and a local rule each have multiple consumers. The
    # borrow belongs to each use, even if the rule expands from another line.
    windows = HERE / "windows.kvist"
    info = run(compiler, "lifetimes", windows, "--calls")
    uses = [row for row in csv.DictReader(info.splitlines(), delimiter="\t") if row["kind"] == "borrow"]
    lines = windows.read_text().splitlines()
    for binding, expected in (("view-totals", 3), ("combined", 2), ("take-groups", 1)):
        rows = [row for row in uses if row["call"] == binding]
        assert len(rows) == expected, rows
        for row in rows:
            source = lines[int(row["line"])-1]
            assert source[int(row["column"])-1:].startswith(binding), row
            assert row["declaration"] == "finish-window" and "s.items" in row["detail"], row
    for folder in ("batch", "billing", "example"):
        shutil.copytree(HERE / folder, work / folder)
    main = work / "example/main.kvist"
    output = work / "report.odin"
    timings = work / "timings.json"
    rule = work / "billing/billing.kvist"
    original = rule.read_text()
    command = (stock, "compile", main, "--packages", "-o", output, "--timings-json", timings)

    def check(batches, first):
        run(*command)
        generated = output.read_bytes()
        run(*command)
        if json.loads(timings.read_text())["cache_status"] != "hit" or generated != output.read_bytes():
            raise RuntimeError("unchanged rule was not reused")
        text = run("odin", "run", output, "-file", "-warnings-as-errors")
        expected = f"Batches {batches}\nRevenue 195\nFirst batch {first}"
        if text != expected:
            raise RuntimeError(f"expected {expected!r}, got {text!r}")
        run(*command, cold=True)
        if generated != output.read_bytes():
            raise RuntimeError("warm and cold compiles disagree")

    check("[145, 50]", 145)
    stamp = rule.stat()
    rule.write_text(original.replace("(partition-all 2)", "(partition-all 1)"))
    os.utime(rule, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
    check("[100, 45, 50]", 100)

    # The author chooses the name after the compiler binary already exists.
    package = work / "batch/batch.kvist"
    package.write_text(package.read_text().replace("partition-all", "groups-of"))
    rule.write_text(original.replace("partition-all", "groups-of"))
    check("[145, 50]", 145)
    print("Referred, edited and renamed library steps agree across cold and warm builds.")

    # Standard streams exercise real short reads, binary data and the
    # distinction between a partial output and a successful process.
    unpack = work / "unpack.odin"
    binary = work / ("unpack.exe" if os.name == "nt" else "unpack")
    run(compiler, "compile", HERE / "unpack/main.kvist", "--packages", "-o", unpack)
    run("odin", "build", unpack, "-file", "-warnings-as-errors", "-out:" + str(binary))
    for packed, decoded, failure in (
        (b"", b"", ""),
        (bytes([2, 65, 1, 66, 0, 99]), b"AAB", ""),
        (bytes([64, 0, 1, 200]), bytes(64) + bytes([200]), ""),
        (bytes([2, 65, 1]), b"AA", "Truncated after 2 bytes"),
        (bytes([1, 65, 65, 66]), b"A", "BadRecord after 1 byte"),
        (bytes([2, 65, 1, 201]), b"AA", "Overload after 2 bytes"),
        (bytes([1, 66]) * 5000, b"B" * 5000, ""),
    ):
        result = subprocess.run([binary], input=packed, capture_output=True, timeout=30)
        if (result.returncode != int(bool(failure)) or result.stdout != decoded
                or result.stderr.decode().strip() != failure):
            raise RuntimeError(f"stream decoder returned {result.returncode}, "
                               f"{len(result.stdout)} bytes, {result.stderr!r}")
    print("Stream decoder preserved the exact prefix and exit status across seven inputs.")

    measure = work / "measure.odin"
    run(compiler, "compile", HERE / "measure/main.kvist", "--packages", "-o", measure)
    text = measure.read_text()
    plans = ("direct", "subtotals", "blocks", "groups", "windows", "interpose", "reverse",
             "checked", "sampled", "checked-windows", "decoded", "overloaded", "written")
    if text.count("interval__reduce_interval(") != len(plans) or "experimental-" in text:
        raise RuntimeError("expected a single direct reduction per implementation")
    rows = run("odin", "run", measure, "-file", "-warnings-as-errors", "-o:speed")
    print(rows)
    counts = {name: tuple(map(int, numbers))
              for name, *numbers in (line.split() for line in rows.splitlines()[1:])}
    for name in plans:
        total, pulls, allocations, live = counts[name]
        expected = 1 if name in ("windows", "reverse", "checked-windows") else 0
        if (total, pulls, live) != (1024, 63, 0) or (name != "groups" and allocations != expected):
            raise RuntimeError(f"unexpected result for {name}: {counts[name]}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    parser.add_argument("--stock", type=lambda path: Path(path).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-open-") as temp:
        verify(Path(temp).resolve(), args.compiler, args.stock)
