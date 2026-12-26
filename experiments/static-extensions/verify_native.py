"""Check native and Data calls sharing automatic names and cached packages."""

import json
import os
from pathlib import Path
import shutil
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
        return b"\n".join(code for path, code in cached.items() if path.suffix == ".odin")

    def check_native(*args):
        code = check(*args)
        for marker in (b"kvist_data_", b"Data_Kind :: enum", b"arr__"):
            assert marker not in code, marker
        return code

    # An unannotated homogeneous vector still selects a native array.
    # Adding the Data annotation changes the implementation of nth.
    native = """(package main)
(defn main []
  (let [xs ([]int [1 2 3]) value (nth xs 1)]
    (println (count xs) (= value 2))))
"""
    check_native(native, "3 true")
    inferred = native.replace("([]int [1 2 3])", "[1 7 3 4]")
    check_native(inferred, "4 false")
    data_code = check(inferred.replace("xs [", "xs: Data ["), "4 false")
    assert b"kvist_data_" in data_code
    check_native(native.replace("1 2 3", "1 2"), "2 true")
    check_native(native, "3 true", "hit")

    pipeline = """(package main)
(defn odd? [x: int] -> bool (= (% x 2) 1))
(defn twice [x: int] -> int (* x 2))
(defn main []
  (let [xs ([]int [1 2 3])]
    (println (->> xs (filter odd?) (map twice) (reduce + 0)))))
"""
    assert b"__append_native_bang" in check_native(pipeline, "8")
    managed = """(package main)
(defn wrap [x: int] -> Data [x])
(defn keep? [row: Data] -> bool (= (nth row 0) 2))
(defn main []
  (let [xs ([]int [1 2 3]) rows (->> xs (map wrap) (filter keep?))]
    (println (count rows) (= (nth (nth rows 0) 0) 2))))
"""
    assert b"kvist_data_append_retained" in check(managed, "1 true")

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
    # The link step must never suppress diagnostics in omitted library code.
    root = shutil.copytree(Path(env["KVIST_ROOT"]), trial / "library")
    extra = root / "data/collections/extra.kvist"
    main.write_text(native)
    # A package with mutable state must be kept, even for a native call.
    extra.write_text("(package collections)\n(defvar- link-marker: int 17)\n")
    library_env = dict(env, KVIST_ROOT=str(root))
    full = compile_graph(run, compiler, main, trial, library_env)
    assert any(b"link_marker" in code for path, code in full.items() if path.suffix == ".odin")
    extra.write_text("(package collections)\n" + unused.replace("buf[:]", "buf[1:]"))
    for settings in (env, fresh):
        result = run(compiler, "frontend-check", main, failure=error,
                     env=dict(settings, KVIST_ROOT=str(root)))
        assert "extra.kvist:2:" in result.stderr, result.stderr
    print("Native and Data linking, cached edits, callbacks, adapters and unused body errors passed.")
