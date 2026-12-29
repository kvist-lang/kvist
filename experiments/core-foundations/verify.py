"""Exercise composed rules and both adapters as one application."""
import argparse
import csv
import json
import os
from pathlib import Path
import platform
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
    trial = work / "combined-trial/core-foundations"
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
                diagnostic = run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output,
                                 cold=cold, error=error)
                if error and printer not in source:
                    assert "app/main.kvist:11:17: no implementation of print-to" in diagnostic, diagnostic
                    assert "report/report.kvist:7:4: note: report.forward -> write-later -> Printable.print-to" in diagnostic
                if error is None:
                    code = output.read_text()
                    assert "versions__compare_versions(" in code and "vprint__print_version(" in code
                    assert run("odin", "run", output, "-file", "-warnings-as-errors") == "1.12.1"
    report = run(compiler, "lifetimes", app, "--calls")
    rows = [r for r in csv.DictReader(report.splitlines(), delimiter="\t") if r["call"] == "report.forward"]
    assert len(rows) == 3 and sum(r["kind"] == "direct" for r in rows) == 1, rows
    paths = {r["declaration"]: r["detail"] for r in rows if r["kind"] == "implementation"}
    assert paths == {"compare-versions": "report.forward -> write-later -> ops.later -> Comparable.compare",
                     "print-version": "report.forward -> write-later -> Printable.print-to"}, rows
    print("Comparison and printing stayed independent across missing, conflicting and reordered imports.")

    # An editor submits this expression at a nonzero line and column.
    # Text diagnostics use eval-relative positions. The structured error
    # must instead identify the selected region in the editor buffer.
    context = trial / "combined/repl/main.kvist"
    context.parent.mkdir()
    context.write_text(original.split("(defn main")[0].replace(printer, "") + "(defn main [] (println 0))\n")
    expression = "(report.forward (model.Version 1 4 0) (model.Version 1 12 1) (os.to-writer os.stdout))"
    requests = [dict(id="missing", op="eval", source=expression, source_path="editor.kvist", line=42, column=5),
                dict(id="next", op="eval", source="(+ 40 2)")]
    events = run(compiler, "repl", context, "--protocol", "jsonl",
                 stdin="".join(json.dumps(r) + "\n" for r in requests))
    events = [json.loads(line) for line in events.splitlines()]
    error, note = next(e["diagnostics"] for e in events if e["kind"] == "diagnostics" and e["id"] == "missing")
    assert (error["severity"], error["source_path"], error["line"], error["column"]) == ("error", "editor.kvist", 42, 6)
    assert note["severity"] == "note" and note["source_path"].endswith("report/report.kvist")
    assert (note["line"], note["column"], note["message"]) == (7, 4, paths["print-version"]), note
    failure, success = [e for e in events if e["kind"] == "complete"]
    assert not failure["success"] and "main.kvist:<eval>:1:2:" in failure["message"] and expression in failure["message"]
    assert success["success"] and any(e["kind"] == "output" and e["text"].strip() == "42" for e in events)
    print("Editor diagnostics and REPL text agreed on the caller and the imported operation.")


def verify_lookup_output(work, compiler, run):
    # Reuse the real printer and the bounded writer from the combined trial.
    trial = work / "combined-trial/core-foundations"
    for name in ("lookup-output", "lookup/query", "lookup/catalog"):
        shutil.copytree(HERE / name, trial / name)
    app = trial / "lookup-output/app/main.kvist"
    adapter = trial / "lookup-output/adapters/adapters.kvist"
    source = app.read_text()
    printer = '(import vprint "../../printing/version")'
    original = adapter.read_text()
    stamp = adapter.stat()
    assert printer in source and original.count("p.units") == 1
    output = work / "lookup-output.odin"
    for flags in ((), ("--packages",)):
        for mode in ("original", "edit", "missing", "restored"):
            app.write_text(source.replace(printer, "") if mode == "missing" else source)
            adapter.write_text(original.replace("p.units", "p.sku  ") if mode == "edit" else original)
            os.utime(adapter, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            for cold in (False, True):
                error = "expected Printable receiver, got Version" if mode == "missing" else None
                diagnostic = run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output,
                                 cold=cold, error=error)
                if error:
                    assert "app/main.kvist:" in diagnostic and "report.render-entry -> out.render" in diagnostic
                    continue
                expected = "42/42" if mode == "edit" else "42/17"
                actual = run("odin", "run", output, "-file", "-warnings-as-errors").strip()
                assert actual == "true true false 0 1.2.3 " + expected, (mode, actual)
    report = run(compiler, "lifetimes", app, "--calls")
    by_line = {}
    for row in csv.DictReader(report.splitlines(), delimiter="\t"):
        if row["call"] == "report.render-entry" and row["kind"] == "implementation":
            by_line.setdefault(int(row["line"]), set()).add(row["declaration"])
    assert list(by_line.values()) == [{"by-major", "print-version"}, {"by-sku", "product"},
                                      {"by-sku", "product"}], by_line
    print("Lookup selected the output adapter for each concrete value through edits and a missing printer.")


def verify_lookup_methods(work, compiler, run):
    trial = work / "independent"
    shutil.copytree(HERE / "lookup-methods", trial)
    policy = trial / "policy/policy.kvist"
    assert len(run(compiler, "requirements", policy).splitlines()) == 1
    app = trial / "app/main.kvist"
    calls = csv.DictReader(run(compiler, "lifetimes", app, "--calls").splitlines(), delimiter="\t")
    selected = [(r["call"], r["declaration"]) for r in calls if r["kind"] == "selected"]
    assert selected == [("s.at", "ranked"), ("s.by-sku", "price"), ("s.by-sku", "price")], selected
    output = work / "independent.odin"
    source = app.read_text()
    for flags in ((), ("--packages",)):
        for before, after, error in (
            ("s.at", "s.by-sku", "no implementation of by-sku for Ranking"),
            ("top.sku -1", "19 -1", "expected SKU, got int"),
            ("top.sku -1", "top.sku true", "expected bool, got int"),
            ("", "", None),
        ):
            app.write_text(source.replace(before, after))
            run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output, error=error)
        code = output.read_text()
        assert "s__ranked," in code and "s__price," in code
        assert run("odin", "run", output, "-file", "-warnings-as-errors").strip() == "17 0 -1"
    print("Independent protocols and a plain function shared one static lookup policy.")


def verify_membership(work, compiler, run):
    trial = work / "members"
    for name in ("membership", "lookup/catalog", "lookup/query"):
        shutil.copytree(HERE / name, trial / name)
    ops = trial / "membership/ops/ops.kvist"
    app = trial / "membership/app/main.kvist"
    source, stamp = ops.read_text(), ops.stat()
    default = source.replace("(defn- by-lookup", "(defn contains?").replace(
        "(def contains? (overload by-lookup in-range))", "")
    reversed_group = source.replace("by-lookup in-range", "in-range by-lookup")
    assert default != source != reversed_group and len(source) == len(reversed_group)
    output = work / "membership.odin"
    for flags in ((), ("--packages",)):
        for text in (source, reversed_group, default, source):
            ops.write_text(text)
            os.utime(ops, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            report = run(compiler, "lifetimes", app, "--calls")
            rows = list(csv.DictReader(report.splitlines(), delimiter="\t"))
            selected = {r["declaration"] for r in rows if r["kind"] == "selected"}
            through_loop = [r["declaration"] for r in rows
                            if r["kind"] == "implementation" and r["call"] == "m.all-present?"]
            assert selected == (set() if text == default else {"in-range", "by-lookup"}), rows
            assert through_loop == (["count-at", "by-sku"] if text == default else ["by-sku"]), rows
            for cold in (False, True):
                run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output, cold=cold)
                code = output.read_text()
                assert ("__in_range(xs, key)" in code) == (text != default), code
                assert ("__count_at(xs, key)" in code) == (text == default), code
                assert "__by_sku(xs, key)" in code
                assert run("odin", "run", output, "-file", "-warnings-as-errors").strip() == "true false true true"
    print("Membership agreed with its generic definition across override removal, reordering and restoration.")


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    # Mirror kvist test on Apple Silicon. Odin can crash in LLVM's
    # function passes even for a single generated file (odin-compatibility.md).
    serial_codegen = platform.system() == "Darwin" and platform.machine() == "arm64"

    def run(*args, error=None, cold=False, stdin=None):
        if serial_codegen and args[:2] in (("odin", "run"), ("odin", "test")):
            args += ("-no-threaded-checker", "-thread-count:1")
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=240,
                                input=stdin, env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode:
            raise RuntimeError(f"{args!r} exited with {result.returncode}\n{result.stdout}{result.stderr}")
        return result.stderr if error else result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    for suite in ("native-results", "callbacks", "combined", "lookup", "reader-consumer", "lookup-output", "membership",
                  "lookup-keys", "lookup-ownership", "requirements", "lookup-methods",
                  "composition", "tests", "resolution", "identity", "manifest-tests",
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
    verify_lookup_output(work, compiler, run)
    verify_membership(work, compiler, run)
    verify_lookup_methods(work, compiler, run)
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
