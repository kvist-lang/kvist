"""Check native and Data calls sharing automatic names and cached packages."""

import json
import os
from pathlib import Path
import tempfile


def compile_graph(run, compiler, main, out, env):
    # Relative package imports use the root file's name. Start a fresh
    # directory each time so a removed package cannot mask a difference.
    with tempfile.TemporaryDirectory(dir=out) as directory:
        root = Path(directory)
        run(compiler, "compile", main, "--packages", "-o", root / "main.odin",
            "--map", root / "main.map", env=env)
        assert (root / "main.map").stat().st_size
        return {p.relative_to(root): p.read_bytes() for p in root.rglob("*") if p.is_file()}


def test_native_edits(compiler, work, run):
    trial = work / "native-edits"
    trial.mkdir()
    main = trial / "main.kvist"
    timing = trial / "time.json"
    env = dict(os.environ, KVIST_CACHE_DIR=str(trial / "cache"))
    fresh = dict(env, KVIST_NO_COMPILE_CACHE="1")

    def check(program, expected, status="miss"):
        main.write_text(program)
        result = run(compiler, "run", main, "--ownership-audit", "--timings-json", timing, env=env)
        assert result.stdout.strip() == expected, result.stdout
        assert json.loads(timing.read_text())["cache_status"] == status
        cached = compile_graph(run, compiler, main, trial, env)
        clean = compile_graph(run, compiler, main, trial, fresh)
        changed = [p for p in cached.keys() | clean.keys() if clean.get(p) != cached.get(p)]
        assert not changed, changed

    # No explicit imports, Data type names or changes to top-level names.
    # The literal alone changes the type selected by the same nth call.
    native = """(package main)
(defn main []
  (let [xs ([]int [1 2 3]) value (nth xs 1)]
    (println (count xs) (= value 2))))
"""
    check(native, "3 true")
    check(native.replace("([]int [1 2 3])", "[1 7 3 4]"), "4 false")
    check(native.replace("1 2 3", "1 2"), "2 true")
    check(native, "3 true", "hit")

    # A transitive collection import precedes the explicit Data alias.
    # Both map calls use the same overload group. The history adapter
    # and the nested Data vectors require distinct nth implementations.
    adapter = trial / "history/adapter.kvist"
    adapter.parent.mkdir()
    library = """(package history)
(import c "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(defstruct History [values: []int])
(defn at [xs: History, i: int] -> int xs.values[i])
(extend-type History c.Indexed (nth at))
"""
    adapter.write_text(library)
    mixed = """(package main)
(import h "history")
(import data "kvist:data")
(defn square [x: int] -> int (* x x))
(defn wrap [x: Data] -> Data [x])
(def project (overload square wrap))
(defn main []
  (let [xs ([]int [2 3 4]) ys (map project xs) :defer
        docs: Data [5 6] rows (map project docs)
        view (h.History ys[:])]
    (println (nth view 1) (data.int (nth (nth rows 0) 0)))))
"""
    check(mixed, "9 5")
    check(mixed.replace("rows 0", "rows 1"), "9 6")

    # Drop all Data use. Uncalled bodies in both packages must still be
    # checked, including when imported forms can be reused.
    adapted = native.replace("(defn main", '(import h "history")\n(defn main')
    unused = "(defn unused [] -> []int (let [buf ([dynamic]int [1 2 3])] buf[:]))\n"
    adapter.write_text(library + unused)
    check(adapted.replace("(nth xs 1)", "(nth (h.History xs) 1)") + unused, "3 true")
    for path in (main, adapter):
        original = path.read_text()
        path.write_text(original.replace("buf[:]", "buf[1:]"))
        error = "cannot return a partial slice of a local allocation"
        cached = run(compiler, "frontend-check", main, failure=error, env=env)
        clean = run(compiler, "frontend-check", main, failure=error, env=fresh)
        assert cached.stderr == clean.stderr
        assert f"{path.name}:{len(original.splitlines())}:" in cached.stderr, cached.stderr
        path.write_text(original)
    print("Automatic native/Data edits, overloaded callbacks, an Indexed adapter and unused body errors passed.")
