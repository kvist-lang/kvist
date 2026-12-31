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


def test_generated_calls(compiler, work, run):
    # No complete operation spelling anywhere in the sources. A caller
    # can use an imported macro even when its package never calls it.
    trial = work / "generated-calls"
    library = trial / "library"
    shutil.copytree(Path(os.environ["KVIST_ROOT"]), library)
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(trial / "cache"))
    fresh = dict(env, KVIST_NO_COMPILE_CACHE="1")
    main = trial / "main.kvist"
    macros = trial / "ops/macros.kvist"
    macros.parent.mkdir()
    macros.write_text("""(package ops)
(defmacro total [xs]
  (let [op (symbol (str "red" "uce"))]
    (list op '+ 0 xs)))
(defmacro at [xs i] (list (symbol (str "n" "th")) xs i))
""")
    main.write_text("""(package main)
(import helpers "ops")
(defn main []
  (let [xs ([]int [2 4 6])]
    (println (helpers.total xs))))
""")

    def result(expected, cache):
        r = run(compiler, "run", main, "--explain-cache", "--ownership-audit", env=env)
        assert r.stdout.strip() == expected, r.stdout
        assert f"cache: {cache}" in r.stderr, r.stderr
        assert compile_graph(run, compiler, main, trial, env) == compile_graph(run, compiler, main, trial, fresh)

    result("12", "miss")
    result("12", "hit")
    coll = library / "coll/coll.kvist"
    original = coll.read_text()
    coll.write_text(original.replace("(+ acc x)", "(+ (+ acc x) 1)"))
    result("15", "miss")
    coll.write_text(original)
    result("12", "hit")
    assert run(compiler, "eval", main, "(helpers.total ([]int [2 5]))", env=env).stdout.strip() == "7"

    # Explicit referral from core and qualification use the same library.
    simple = main.read_text()
    main.write_text(simple.replace('(import helpers', '(import "kvist:core" :as k :refer [reduce])\n(import helpers'))
    result("12", "miss")
    main.write_text(simple)

    # Now it is the dependency that needs late resolution, including
    # when a different alias has already loaded that dependency.
    macros.write_text(macros.read_text() + "(defn sum [xs: []int] -> int (total xs))\n")
    main.write_text(main.read_text().replace("helpers.total", "helpers.sum"))
    result("12", "miss")
    main.write_text(main.read_text().replace("2 4 6", "2 4 8"))
    result("14", "miss")
    main.write_text(main.read_text().replace('(import helpers', '(import c "kvist:coll")\n(import helpers'))
    result("14", "miss")

    # Binding the same name in a let wins over the implicit operation.
    main.write_text("""(package main)
(import helpers "ops")
(defn last-value [xs: []int, i: int] -> int xs[2])
(defn main []
  (let [xs ([]int [2 4 6]) nth last-value]
    (println (helpers.at xs 0))))
""")
    result("6", "miss")
    # A function declared in the importing package has priority even
    # though its emitted name is qualified and the macro emits a bare name.
    ops = macros.read_text()
    macros.write_text(ops + """(defn nth [xs: []int, i: int] -> int xs[2])
(defn lookup [xs: []int] -> int (at xs 0))
""")
    main.write_text(simple.replace("helpers.total", "helpers.lookup"))
    result("6", "miss")
    macros.write_text(ops)
    custom = trial / "choice"
    custom.mkdir()
    (custom / "choice.kvist").write_text("(package choice)\n(defn nth [xs: []int, i: int] -> int xs[1])\n")
    main.write_text(simple.replace("helpers.total xs", "helpers.at xs 0").replace(
        '(import helpers', '(import "choice" :refer [nth])\n(import helpers'))
    result("4", "miss")
    # Each form must discover its own library dependency in isolation.
    main.write_text("""(package main)
(import k "kvist:core")
(defn main []
  (let [xs ([]int [1 2 1])
        ys (->> xs k.distinct) :defer]
    (println (count ys))))
""")
    result("2", "miss")
    result("2", "hit")
    main.write_text("""(package tests)
(import t "kvist:test")
(t.deftest conditional
  (let [xs: Data [1 2 1]
        a (cond-> xs true distinct)
        b (cond-> xs false distinct)]
    (t.is (= a [1 2]))
    (t.is (= b [1 2 1]))
    (t.is (= xs [1 2 1]))))
""")
    run(compiler, "test", main, "--track-memory", "--ownership-audit", env=env)
    print("Generated and threaded collection calls, lexical shadowing, dependency edits and eval passed.")


def test_application_edits(compiler, work, app, run):
    """Compare whole edited programs, including relative package imports and maps."""
    from bench_apps import EDITS, edit

    for name, (path, _, _) in EDITS.items():
        folder = (work / ("private-" + name)).resolve()
        project = shutil.copytree(app / name, folder / name)
        main = project / "main.kvist"
        timing = folder / "timing.json"
        env = dict(os.environ, KVIST_CACHE_DIR=str(folder / "cache"))
        fresh = dict(env, KVIST_NO_COMPILE_CACHE="1")

        def check(expected, reused, hit=False):
            binary = folder / "program"
            built = run(compiler, "build", main, "--out", binary,
                        "--ownership-audit", "--timings-json", timing, env=env)
            assert "warning[KVO" not in built.stderr, built.stderr
            result = run(binary, project / "sample.edn")
            assert result.stdout == expected, (name, result.stdout)
            report = json.loads(timing.read_text())
            assert report["cache_status"] == ("hit" if hit else "miss"), report
            if not hit:
                assert report["imports_reused"] == reused, report
                if reused:
                    # The entry package depends on the edited procedure body
                    # for borrow analysis. Recheck it along with the changed
                    # package and shared declarations, reusing all other packages.
                    assert report["packages_emitted"] == 3 and report["packages_reused"] > 0, report
            cached = compile_graph(run, compiler, main, folder, env)
            clean = compile_graph(run, compiler, main, folder, fresh)
            changed = [p for p in cached.keys() | clean.keys() if clean.get(p) != cached.get(p)]
            assert not changed, (name, changed)

        sample = (project / "sample.txt").read_text()
        check(sample, False)
        changed = edit(project, sample)
        check(changed, True)
        check(changed, False, hit=True)

        # Moving the declarations below a helper must also move their maps.
        source = project / path
        text = source.read_text()
        moved = text.replace("(defn- ", ";; revised helper\n(defn- ", 1)
        source.write_text(moved)
        check(changed, True)

        # Same dependency set and behavior, different import binding.
        alias = "order" if name == "ledger" else "belt"
        renamed = moved.replace("(import " + alias + " ", "(import renamed ")
        renamed = renamed.replace(alias + ".", "renamed.")
        assert renamed != moved
        source.write_text(renamed)
        check(changed, False)

        # Add an unused helper to the baseline. Moving its return and making
        # it invalid must give the same diagnostic with and without the cache.
        helper = "(defn- unused-view [] -> []int (let [buf ([dynamic]int [1 2 3])] buf[:]))"
        source.write_text(renamed + "\n" + helper + "\n")
        check(changed, False)
        broken = renamed + "\n\n" + helper.replace("buf[:]", "buf[1:]") + "\n"
        source.write_text(broken)
        error = "cannot return a partial slice of a local allocation"
        cached = run(compiler, "frontend-check", main, failure=error, env=env)
        clean = run(compiler, "frontend-check", main, failure=error, env=fresh)
        assert cached.stderr == clean.stderr, (cached.stderr, clean.stderr)
        assert f"{source.name}:{len(broken.splitlines())}:" in cached.stderr, cached.stderr
        source.write_text(broken.replace("buf[1:]", "buf[:]"))
        check(changed, True)
    print("Private application edits, diagnostics, shifted maps, exact hits and changed aliases passed.")
