"""Exercise composed rules and both adapters as one application."""
import argparse
import csv
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify_resolution(work, compiler, run):
    # Exercise the same imported expansion in packages with colliding names.
    trial = work / "core-foundations"
    for name in ("rules", "functions", "sequences"):
        shutil.copytree(HERE / name, trial / name)
    shutil.copytree(HERE.parent / "core-expansion/collect", work / "core-expansion/collect")
    (trial / "app").mkdir()
    source = trial / "app/main.kvist"
    rules = trial / "rules/rules.kvist"
    # Reuse a saved generic step from a second package. An equal-size
    # body edit must invalidate its caller even with unchanged metadata.
    original = rules.read_text() + """
(defn- adjust [x: $T] -> T (+ x x))
(def adjusted (comp (map adjust) (distinct-by functions.identity)))
"""
    stat = rules.stat()
    source.write_text("""(package main)
(import "../functions" :refer [comp])
(import "../sequences" :refer [mapcat])
(import "../rules" :refer [add twice flat scored items])
(defn comp [a: int b: int] -> int (* a b))
(defn mapcat [x: int] -> int (+ 5 x))
(def pipeline (functions.comp flat scored))
(def score (functions.comp twice add))
(def rows (sequences.mapcat items))
(defn main []
  (let [xs ([]rules.Batch [(rules.Batch ([]int [1 2 3]))])]
    (println (comp 6 7) (mapcat 6) (score 2)
             (rules.total xs) (transduce pipeline + 0 xs) (transduce rows + 0 xs)
             (transduce rules.adjusted + 0 ([]int [2 2 3])))))
""")
    output = work / "scope.odin"
    for before, after, expected in (
        ("(* x 2)", "(* x 2)", "42 11 6 18 18 6 10"),
        ("(* x 2)", "(* x 3)", "42 11 9 27 27 6 10"),
        ("(+ x x)", "(- x x)", "42 11 6 18 18 6 0"),
    ):
        rules.write_text(original.replace(before, after))
        os.utime(rules, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", source, "--packages", "--ownership-audit", "-o", output, cold=cold)
            actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
            assert actual == expected, (after, cold, actual)
    print("Qualified steps, referred operands, local procedures and cached library rules agreed.")

    # Two Ro Agent Ops modules already use identity as an import alias.
    # Qualified calls and bare function values must resolve independently.
    source.write_text("""(package main)
(import identity "../rules")
(import "../functions" :refer [identity])
(defn main []
  (let [xs (map identity ([]int [2 3]))]
    (println (identity.add 7) (identity 7) xs[0])))
""")
    for flags in ((), ("--packages",)):
        run(compiler, "compile", source, *flags, "--ownership-audit", "-o", output)
        assert run("odin", "run", output, "-file", "-warnings-as-errors").strip() == "8 7 2"
    print("A package alias and a referred generic function shared the name identity.")

    source.write_text("""(package main)
(import "../functions" :refer [comp])
(defn add [n: int] -> int (+ n 1))
(defn twice [n: int] -> int (* n 2))
(defn main [] (println 0))
""")
    forms = ["(def rule (comp twice add))", "(rule 2)",
             "(def xf (comp (map twice) (map add)))", "(transduce xf + 0 ([]int [1 2 3]))",
             "(def rule (comp add twice))", "(rule 2)", "(def rule (comp add unknown))",
             "(rule 2)", "(defn comp [a: int b: int] -> int (* a b))", "(comp 6 7)",
             "(rule 2)", "(transduce xf + 0 ([]int [1 2 3]))"]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                       for i, f in enumerate(forms))
    lines = run(compiler, "repl", source, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in lines.splitlines()]
    values = [event["text"].strip() for event in events if event["kind"] == "output"]
    ok = [event["success"] for event in events if event["kind"] == "complete"]
    assert values == ["6", "15", "5", "5", "42", "5", "15"], (values, ok)
    assert ok == [i != 6 for i in range(len(forms))], ok
    print("An ordinary comp shadowed the import without rebinding either retained rule.")


def verify_manifest(work, compiler, run):
    output = work / "manifest.odin"
    for flags in ((), ("--packages",)):
        run(compiler, "compile", HERE / "manifest-app/main.kvist", "--ownership-audit",
            *flags, "-o", output)
        if not flags:
            code = output.read_text()
            assert "return manifest__major(manifest__version(" in code
            assert "version__print_version(v, dst)" in code
            assert re.search(r"(\w+) := make\(map\[model__Version\]bool\)\s+defer delete\(\1\)", code)
            assert "collect__expand(" not in code
        actual = run("odin", "run", output, "-file", "-warnings-as-errors")
        assert actual == "1.2.0\n1.3.0\n", actual
    print("The manifest streamed pages with a scoped key map and direct printer calls.")


def verify_forwarding(work, compiler, run):
    trial = work / "forwarding"
    for name in ("app", "rules", "aggregation"):
        shutil.copytree(HERE / "callbacks" / name, trial / name)
    rules = trial / "rules/rules.kvist"
    original = rules.read_text()
    stat = rules.stat()
    baseline = "12 9 7 7 297 12"
    # A local procedure shares the generic function's name. Repeated
    # calls to the same forwarder must distinguish all six operands.
    for flags in ((), ("--packages",)):
        for before, after, expected in (
            ("", "", baseline),
            ("(+ x x)", "(- x x)", "0 9 7 7 297 0"),
            ("(+ n 1)", "(+ n 2)", "12 12 7 7 297 12"),
            ("adjust [n: int", "adjust [n: f64", None),
            ("", "", baseline),
        ):
            edited = original.replace(before, after) if before else original
            assert len(edited) == len(original) and (not before or edited != original)
            rules.write_text(edited)
            os.utime(rules, ns=(stat.st_atime_ns, stat.st_mtime_ns))
            output = work / "forwarded.odin"
            for cold in (False, True):
                error = "accepts int" if expected is None else None
                run(compiler, "compile", trial / "app/main.kvist", *flags, "--ownership-audit",
                    "-o", output, error=error, cold=cold)
                if expected is not None:
                    actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
                    assert actual == expected, (flags, after, cold, expected, actual)
    print("Forwarded functions and overloads followed independent edits, rejection and restoration.")


def verify_combined(work, compiler, run):
    trial = work / "requirements/core-foundations"
    for name in ("combined", "model", "ordering/ops", "ordering/versions",
                 "printing/output", "printing/version"):
        shutil.copytree(HERE / name, trial / name)
    shutil.copytree(HERE.parent / "framed-stream/sink", trial.parent / "framed-stream/sink")
    other = trial / "printing/alternate"
    shutil.copytree(trial / "printing/version", other)
    adapter = other / "version.kvist"
    adapter.write_text(adapter.read_text().replace("(package version)", "(package alternate)"))

    app = trial / "combined/app/main.kvist"
    original = app.read_text()
    order = '(import versions "../../ordering/versions")'
    printer = '(import vprint "../../printing/version")'
    conflict = '(import alternate "../../printing/alternate")'
    output = work / "requirements.odin"
    for flags in ((), ("--packages",)):
        for source, error in (
            (original, None),
            (original.replace(order, ""), "expected Comparable receiver, got Version"),
            (original.replace(printer, ""), "no implementation of print-to for Version"),
            (original.replace(printer, printer + "\n" + conflict), "duplicate adoption of Printable for Version"),
            (original.replace(order + "\n" + printer, printer + "\n" + order), None),
        ):
            app.write_text(source)
            for cold in (False, True):
                run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output, cold=cold, error=error)
                if error is None:
                    code = output.read_text()
                    assert "versions__compare_versions(" in code and "vprint__print_version(" in code
                    assert run("odin", "run", output, "-file", "-warnings-as-errors") == "1.12.1"
    print("Comparison and printing stayed independent across missing, conflicting and reordered imports.")


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, error=None, cold=False, stdin=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=240,
                                input=stdin, env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    for suite in ("native-results", "callbacks", "combined", "composition", "tests", "resolution", "identity", "manifest-tests",
                  "local", "combinators", "runtime", "expansion", "inbox-tests"):
        generated = work / (suite + ".odin")
        run(compiler, "test", HERE / suite / "main.kvist", "--track-memory",
            "--ownership-audit", "--generated", generated)
        run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
            "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / suite))
        if suite == "identity":
            code = generated.read_text()
            names = re.findall(r"\b(fun__identity__kvist_managed_\d+)", code)
            assert len(set(names)) == 1 and len(names) >= 6, names
            assert " := twice(kvist_item)" in code
    print("Composition, generic identity and selection passed tracked debug and speed tests.")

    verify_combined(work, compiler, run)
    verify_forwarding(work, compiler, run)
    verify_resolution(work, compiler, run)
    verify_manifest(work, compiler, run)
    app = HERE / "app/main.kvist"
    output = work / "flat.odin"
    run(compiler, "compile", app, "--ownership-audit", "-o", output)
    code = output.read_text()
    assert re.search(r"return releases__supported_p\(releases__version\(arg_\d+\)\)", code)
    assert "if releases__eligible_p(kvist_item)" in code
    assert "versions__compare_versions(a, b)" in code
    assert "vprint__print_version(best.version, dst)" in code
    assert run("odin", "run", output, "-file", "-warnings-as-errors") == "1.3.5"
    packages = work / "packages.odin"
    run(compiler, "compile", app, "--packages", "--ownership-audit", "-o", packages)
    assert run("odin", "run", packages, "-file", "-warnings-as-errors") == "1.3.5"
    print("Flat and packaged selection agreed, including direct adapter calls.")

    # Edit an exported rule without changing the file size or timestamp.
    # The consumer deliberately shadows a name used by the rule.
    shutil.copytree(HERE / "functions", work / "functions")
    (work / "rules").mkdir()
    (work / "client").mkdir()
    library = work / "rules/rules.kvist"
    client = work / "client/main.kvist"
    original = """(package rules)
(import fun "../functions")
(defn- add [n: int] -> int (+ n 1))
(defn- twice [n: int] -> int (* n 2))
(def score (fun.comp twice add))
"""
    library.write_text(original)
    stat = library.stat()
    client.write_text("""(package main)
(import rules "../rules")
(import fun "../functions")
(defn add [n: int] -> int (+ n 9))
(defn twice [n: int] -> int (* n 2))
(def score (fun.comp add rules.score))
(defn main [] (println (rules.score 2) (score 2) (transduce (map rules.score) + 0 ([]int [1 2]))))
""")
    for before, after, expected in (("1", "1", "6 15 10"), ("1", "3", "10 19 18"),
                                    ("int (+", "u32 (+", None), ("1", "1", "6 15 10")):
        library.write_text(original.replace(before, after))
        os.utime(library, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, False, True):
            run(compiler, "compile", client, "--packages", "--ownership-audit", "-o", packages,
                cold=cold, error="comp expects int" if expected is None else None)
            if expected is not None:
                assert run("odin", "run", packages, "-file", "-warnings-as-errors").strip() == expected
    report = run(compiler, "lifetimes", client, "--calls")
    calls = {row["call"]: row for row in csv.DictReader(report.splitlines(), delimiter="\t")}
    selected = calls["rules.score"]
    assert selected["kind"] == "direct" and selected["declaration"] == "score", selected
    assert Path(selected["target_file"]).resolve() == library.resolve(), selected
    print("Cold and warm imports followed body and signature edits and recovered after a failed build.")

    header = """(package main)
(import fun "../functions")
(defn add [n: int] -> int (+ n 1))
(defn twice [n: int] -> int (* n 2))
(defn positive? [x: int] -> bool (> x 0))
(defn yes? [x: bool] -> bool x)
"""
    client.write_text(header.replace('(import fun', '(import "../functions" :refer [every-pred some-fn complement])\n(import fun')
                      + """(defn open? [x: int] -> bool (< x 4))
(def selected? (every-pred open? positive?))
(def otherwise? (complement selected?))
(def either? (some-fn selected? otherwise?))
(def score (fun.comp twice add))
(def score-valid (comp (filter selected?) (map score)))
(defn main [] (println (transduce score-valid + 0 ([]int [0 1 2 3 4])) (either? 10)))
""")
    assert run(compiler, "run", client, "--ownership-audit").strip() == "18 true"

    for case, error in (
        ("(def f (fun.comp add positive?))", "comp expects int"),
        ("(def f (fun.every-pred positive? yes?))", "must accept int"),
        ("(def f (fun.some-fn positive? add))", "must return bool"),
        ("(def f (fun.comp add unknown))", "named unary function"),
        ("(defn f [] (let [twice 2 g (fun.comp twice add)] (println g)))", "named unary function"),
        ("(defn fresh [n: int] -> []int (make []int n))\n"
         "(def grow (fun.comp fresh add))\n"
         "(defn expand [$f: (fn [x: int] -> []int) xs: []int] -> int (transduce (mapcat f) + 0 xs))\n"
         "(defn bad [xs: []int] -> int (expand grow xs))", "must return a borrowed slice"),
        ('(defn fmt-name [n: int] -> string (str "no " n))\n'
         '(defn width [s: string] -> int (len s))\n(def chars (fun.comp width fmt-name))',
         "returns an owned result"),
    ):
        client.write_text(header + case + "\n")
        run(compiler, "compile", client, "--ownership-audit", "-o", output, error=error)

    client.write_text(header + "(defn main [] (println 1))\n")
    forms = ["(def rule (fun.comp twice add))", "(rule 2)", "(def rule (fun.comp add twice))",
             "(rule 2)", "(def rule (fun.comp add unknown))", "(rule 2)",
             "(transduce (map rule) + 0 ([]int [1 2 3]))"]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                       for i, f in enumerate(forms))
    lines = run(compiler, "repl", client, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in lines.splitlines()]
    values = [event["text"].strip() for event in events if event["kind"] == "output"]
    ok = [event["success"] for event in events if event["kind"] == "complete"]
    assert values == ["6", "5", "5", "15"] and ok == [True] * 4 + [False, True, True], (values, ok)
    print("Type, scope and lifetime diagnostics passed. A failed REPL edit kept the last working rule.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-foundations-") as folder:
        verify(Path(folder), args.compiler)
