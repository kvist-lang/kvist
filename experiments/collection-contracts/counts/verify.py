"""Keep a caller unchanged while its imported key projection changes lifetime."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
CALLER = """(package main)
(import coll "kvist:coll")
(import data "kvist:data")
(import reader "./reader")
(defn names [] -> Data
  (let [name (data.from-string "same") result: Data [name name]] result))
(defn counts [] -> (map string int)
  (coll.count-by reader.key (names)))
"""
READER = """(package reader)
(import data "kvist:data")
(defn key [x: Data] -> string %s)
"""


def verify(work, compiler, packages):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    (work / "app").mkdir()
    (work / "app/main.kvist").write_text(CALLER)
    reader = work / "app/reader/main.kvist"
    reader.parent.mkdir()
    timing = work / "time.json"
    args = [compiler, "compile", "app/main.kvist", *packages, "-o", "out.odin", "--timings-json", timing]
    borrowed = "(data.string x)"
    static = '"fixed"'.ljust(len(borrowed))
    stamp = None
    states = []
    for body in (static, static, borrowed, borrowed, static):
        reader.write_text(READER % body)
        if stamp is None:
            stamp = reader.stat().st_mtime_ns
        os.utime(reader, ns=(stamp, stamp))
        result = subprocess.run(args, cwd=work, env=env, text=True, capture_output=True, timeout=90)
        if body == borrowed:
            if not result.returncode or "returned map keys borrow text" not in result.stderr:
                raise AssertionError((body, result.stdout, result.stderr))
            states.append("rejected")
        else:
            if result.returncode:
                raise AssertionError(result.stderr)
            states.append(json.loads(timing.read_text())["cache_status"])
    if packages and states[1] != "hit":
        raise AssertionError(states)
    print("packages" if packages else "flat", *states)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    options = parser.parse_args()
    for mode in ([], ["--packages"]):
        with tempfile.TemporaryDirectory(prefix="kvist-key-edits-") as tmp:
            verify(Path(tmp), options.compiler.resolve(), mode)
