"""Compare native selection policies in private copies of kvist:coll."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def policies(library):
    # Recreate the former eager reservation in just the four selective reducers.
    full = library
    for elem in ("T", "U"):
        old = f"out (make [dynamic]{elem})\n        dst (addr out)"
        assert full.count(old) == 2
        full = full.replace(old, old.replace(f"]{elem})", f"]{elem} 0 limit)"))
    yield "full", full
    projected = "(min (+ capacity remaining) (max estimate doubled))"
    assert library.count(projected) == 1
    yield "double", library.replace(projected, "doubled")
    assert library.count("(/ 2048 width)") == 1
    for size in (512, 8192):
        yield f"seed-{size}", library.replace("(/ 2048 width)", f"(/ {size} width)")
    yield "current", library


def check(variant, output):
    records = {}
    for line in output.splitlines():
        operation, *values = line.split()
        width, n, stride, length, capacity, calls, total, peak = map(int, values)
        assert length <= capacity <= n and peak == width * capacity, line
        if operation in ("map", "map-indexed") or variant == "full":
            assert capacity == n and calls == int(n > 0) and total == peak, line
        elif not length:
            assert capacity == calls == total == peak == 0, line
        key = width, n, stride, operation
        assert key not in records
        records[key] = values
        print(variant, line)
    assert len(records) == 3 * 4 * (5 * 4 + 2)
    for (width, n, stride, operation), values in records.items():
        if operation in ("keep", "remove", "keep-indexed"):
            assert values == records[width, n, stride, "filter"]


def measure(work, compiler):
    env = dict(PATH=os.environ["PATH"], HOME=str(work), TMPDIR=str(work) + os.sep)
    if compiler is None:
        compiler = work / "kvist"
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                        "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"], env=env, check=True)
    source = work / "main.kvist"
    shutil.copyfile(HERE / "measure.kvist", source)
    lib = work / "library"
    shutil.copytree(ROOT / "src/kvist", lib)
    algorithms = lib / "coll/algorithms.kvist"
    print("policy operation width inputs stride outputs capacity requests total peak")
    for variant, text in policies(algorithms.read_text()):
        algorithms.write_text(text)
        env.update(KVIST_ROOT=str(lib), KVIST_CACHE_DIR=str(work / variant))
        result = subprocess.run([compiler, "run", source], check=True, text=True,
                                cwd=work, env=env, stdout=subprocess.PIPE, timeout=120)
        check(variant, result.stdout)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--experimental", type=lambda s: Path(s).resolve())
    with TemporaryDirectory(prefix="kvist-capacity-") as directory:
        measure(Path(directory).resolve(), parser.parse_args().experimental)
