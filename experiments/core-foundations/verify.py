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

    for suite in ("composition", "tests"):
        generated = work / (suite + ".odin")
        run(compiler, "test", HERE / suite / "main.kvist", "--track-memory",
            "--ownership-audit", "--generated", generated)
        run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
            "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / suite))
    print("Predicate order, composition and selection passed tracked debug and speed tests.")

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
        ("(defn f [] (let [twice 2 g (fun.comp twice add)] (println g)))", "top-level def initializer"),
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
