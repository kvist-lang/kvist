"""Keep a caller unchanged while an imported projection or update changes lifetime."""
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
%s
"""
CASES = (
    ("keys", """(defn counts [] -> (map string int)
  (coll.count-by reader.key (names)))""",
     '(defn key [x: Data] -> string %s)', '"fixed"', '(data.string x)'),
    ("values", """(defn entry [x: Data] -> [bucket: int id: string] (return 0 (data.string x)))
(defn latest [] -> (map int string)
  (let [dst (make (map int string))]
    (discard (coll.by-key! entry reader.step (addr dst) (names))) dst))""",
     """(defn step [prior: string present: bool bucket: int id: string] -> [next: string done: bool]
  (return %s (= id "")))""", 'prior', 'id'),
)


def verify(work, compiler, packages, part, caller, procedure, stable, borrowed):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    (work / "app").mkdir()
    (work / "app/main.kvist").write_text(CALLER % caller)
    reader = work / "app/reader/main.kvist"
    reader.parent.mkdir()
    timing = work / "time.json"
    args = [compiler, "compile", "app/main.kvist", *packages, "-o", "out.odin", "--timings-json", timing]
    width = max(len(stable), len(borrowed))
    stamp = None
    states = []
    for body in (stable, stable, borrowed, borrowed, stable):
        reader.write_text('(package reader)\n(import data "kvist:data")\n' + procedure % body.ljust(width) + '\n')
        if stamp is None:
            stamp = reader.stat().st_mtime_ns
        os.utime(reader, ns=(stamp, stamp))
        result = subprocess.run(args, cwd=work, env=env, text=True, capture_output=True, timeout=90)
        if body == borrowed:
            if not result.returncode or f"returned map {part} borrow text" not in result.stderr:
                raise AssertionError((body, result.stdout, result.stderr))
            states.append("rejected")
        else:
            if result.returncode:
                raise AssertionError(result.stderr)
            states.append(json.loads(timing.read_text())["cache_status"])
    if packages and states[1] != "hit":
        raise AssertionError(states)
    print(part, "packages" if packages else "flat", *states)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    options = parser.parse_args()
    for case in CASES:
        for mode in ([], ["--packages"]):
            with tempfile.TemporaryDirectory(prefix="kvist-map-edits-") as tmp:
                verify(Path(tmp), options.compiler.resolve(), mode, *case)
