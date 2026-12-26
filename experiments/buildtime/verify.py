"""Run the M7 integer trial on the fixed, trusted fixture in this checkout."""

import argparse
import hashlib
import os
from pathlib import Path
import platform
import shutil
import statistics
import struct
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ARGS = (-13, -1, 0, 1, 14, 42)
EXPECTED = (-32, 4, 7, 10, 49, 133)


def run(*args, fail=None, timeout=60):
    result = subprocess.run([str(arg) for arg in args], capture_output=True,
                            text=True, timeout=timeout, cwd=ROOT)
    if fail is not None:
        if result.returncode == 0 or fail not in result.stderr or result.stdout:
            raise RuntimeError(f"expected failure containing {fail!r}, got {result}")
    elif result.returncode:
        raise RuntimeError(f"{args[:4]} failed\n{result.stdout}\n{result.stderr}")
    return result.stdout


def values(command, inputs):
    result = run(*command, *inputs, timeout=8).splitlines()
    numbers = tuple(int(line) for line in result)
    if len(numbers) != len(inputs) or result != list(map(str, numbers)):
        raise RuntimeError("expected exactly one decimal integer per argument")
    return numbers


def timed(fn):
    start = time.perf_counter_ns()
    result = fn()
    return result, (time.perf_counter_ns() - start) / 1e6


def measure(command):
    first, cold = timed(lambda: values(command, ARGS[:1]))
    samples = []
    for _ in range(5):
        batch, elapsed = timed(lambda: values(command, ARGS * 32))
        if batch != EXPECTED * 32 or first != EXPECTED[:1]:
            raise RuntimeError("batch evaluation disagreed with fixture")
        samples.append(elapsed)
    return f"one call {cold:.2f} ms, 192 calls {statistics.median(samples):.2f} ms median"


def literals(numbers):
    return "(package constants)\n" + "".join(
        f"(def answer{i}: int {n})\n" for i, n in enumerate(numbers))


def check_errors(resident, path):
    original = path.read_text()
    limit = 1 << (struct.calcsize("P") * 8 - 1)
    run(*resident, 1, limit, fail="invalid int argument")
    run(*resident, 1, limit - 1, fail=":4:3: score(")
    run(*resident[:-1], "foreign", 1, fail="cross-target int")
    cases = {
        "score(1)": ("(/ n 0)", "(% n 0)", "(+ n 1.0)", "(+ n missing)"),
        "cyclic build dependency": ("(score n)",),
        "interactive results": ("*1",),
        "unsupported build-time call": ("(addr n)", "(println 2)", "(size-of int)", "(read-file n)"),
    }
    for diagnostic, expressions in cases.items():
        for expr in expressions:
            path.write_text(f"(package helper)\n(defn score [n: int] -> int\n  {expr})\n")
            run(*resident, 1, fail=":3:3: " + diagnostic)
    path.write_text("(package helper)\n(defn score [n: int] -> int (- n))\n")
    run(*resident, -limit, fail="score(")
    path.write_text(original.replace("n: int", "n: f64"))
    run(*resident, 1, fail="expected score")
    path.write_text(original + "(def extra 0)\n")
    run(*resident, 1, fail="one ordinary single-expression defn")
    path.unlink()
    run(*resident, 1, fail="cannot read helper")
    path.write_text(original)


def verify(work, cli):
    # Rebuild the worker from one copy of the helper. The resident driver
    # reads that exact file. Negative source cases never reach native code.
    for file in ("worker/main.kvist", "helper/score.kvist"):
        (work / file).parent.mkdir()
        shutil.copyfile(HERE / file, work / file)
    path = work / "helper/score.kvist"
    original = path.read_text()
    edited = original.replace("scaled 7", "scaled 8")
    worker = work / "worker-bin"
    resident = (work / "resident", path, "native")
    runtime = work / "runtime/main.kvist"
    runtime.parent.mkdir()
    runtime.write_text('''(package tests)
(import t "kvist:test")
(import helper "../helper")
(import c "../constants")
(t.deftest matches-runtime
''' + "".join(f"  (t.is (= c.answer{i} (helper.score {arg})))\n"
              for i, arg in enumerate(ARGS)) + ")\n")
    constants = work / "constants/values.kvist"
    constants.parent.mkdir()
    app = work / "consumer/main.kvist"
    app.parent.mkdir()
    app.write_text('(package main)\n(import c "../constants")\n(defn main []\n' +
                   "".join(f"  (println c.answer{i})\n" for i in range(len(ARGS))) + ")\n")

    _, driver_ms = timed(lambda: run("odin", "build", HERE / "driver", "-out:" + str(resident[0])))
    print(f"resident driver build {driver_ms:.2f} ms")
    for mode, source in (("cold", original), ("warm", original), ("edit", edited),
                         ("fresh-edit", edited), ("restore", original)):
        if mode == "fresh-edit":
            os.environ["KVIST_NO_COMPILE_CACHE"] = "1"
        else:
            os.environ.pop("KVIST_NO_COMPILE_CACHE", None)
        if path.read_text() != source:
            path.write_text(source)
        expected = tuple(v + (1 if source == edited else 0) for v in EXPECTED)
        if mode == "cold":
            print("resident", measure(resident))
        computed, semantic_ms = timed(lambda: values(resident, ARGS))
        if computed != expected:
            raise RuntimeError(f"{mode}: resident produced {computed}, expected {expected}")
        worker.unlink(missing_ok=True)
        _, build_ms = timed(lambda: run(cli, "build", work / "worker/main.kvist", "--out", worker))
        if mode == "cold":
            print("worker  ", measure((worker,)))
        native, native_ms = timed(lambda: values((worker,), ARGS))
        if native != computed:
            raise RuntimeError(f"{mode}: {computed}, {native}, expected {expected}")
        generated = literals(computed)
        if not constants.exists() or constants.read_text() != generated:
            constants.write_text(generated)
        artifacts = work / mode
        artifacts.mkdir()
        run(cli, "compile", app, "--packages", "-o", artifacts / "main.odin",
            "--map", artifacts / "main.map")
        graph = {f.relative_to(artifacts): f.read_bytes() for f in artifacts.rglob("*") if f.is_file()}
        odin = b"".join(data for f, data in graph.items() if f.suffix == ".odin")
        if not odin or b"score" in odin or b"helper" in odin:
            raise RuntimeError("the literal-only application still depends on its helper")
        if run(cli, "run", app).splitlines() != list(map(str, expected)):
            raise RuntimeError("consumer produced stale results")
        run(cli, "test", runtime, "--track-memory", "--ownership-audit")
        if mode == "cold":
            baseline = graph
        if mode in ("warm", "restore") and baseline != graph:
            raise RuntimeError(f"{mode} generated packages or source maps differ from baseline")
        if mode == "edit":
            warm = graph
        if mode == "fresh-edit" and warm != graph:
            raise RuntimeError("warm and fresh generated packages or source maps differ")
        key = hashlib.sha256(path.read_bytes()).hexdigest()[:12]
        print(f"{mode} helper={key} worker build {build_ms:.2f} ms, "
              f"resident {semantic_ms:.2f} ms, worker {native_ms:.2f} ms, values {computed}")

    check_errors(resident, path)
    run(worker, "invalid", fail="invalid int argument")
    run(worker, 1 << (struct.calcsize("P") * 8 - 1), fail="invalid int argument")
    try:
        run(worker, 1, timeout=0)
    except subprocess.TimeoutExpired:
        pass
    else:
        raise RuntimeError("worker timeout test failed")
    if values(resident, ARGS) != EXPECTED or values((worker,), ARGS) != EXPECTED:
        raise RuntimeError("recovery failed")
    print("Input, ownership, recovery, worker failure and timeout checks passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kvist", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-buildtime-") as tmp:
        work = Path(tmp).resolve()
        os.environ.update(KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
                          TMPDIR=str(work) + os.sep)
        cli = args.kvist.resolve() if args.kvist else work / "kvist"
        if not args.kvist:
            run("odin", "build", ROOT / "src/cli/kvist", "-out:" + str(cli))
        os.environ.pop("KVIST_NO_COMPILE_CACHE", None)
        print(platform.system(), platform.machine(), "target=native", run("odin", "version").strip(),
              "kvist=" + hashlib.sha256(cli.read_bytes()).hexdigest()[:12])
        verify(work, cli)


if __name__ == "__main__":
    main()
