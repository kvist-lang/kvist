"""Compare explicit functions with the installed core composition helpers."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, standard, extensions):
    library = work / "library"
    shutil.copytree(ROOT / "src/kvist", library)
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, stdin=None, error=None):
        result = subprocess.run(args, cwd=work, text=True, input=stdin, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is not None:
            if result.returncode == 0 or error not in result.stderr:
                raise AssertionError((error, result.returncode, result.stderr[-2000:]))
            return
        if result.returncode:
            raise RuntimeError(f"{args}\n{result.stdout}\n{result.stderr[-2000:]}")
        return result.stdout.strip()

    if not standard:
        standard = work / "standard"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors", "-out:" + str(standard))
    if not extensions:
        extensions = work / "extensions"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(extensions))

    app = work / "main.kvist"
    generated = work / "main.odin"

    def expect(cli, expected, cold=False):
        for flags in ([], ["--packages"]):
            run(cli, "compile", app, *flags, "--ownership-audit", "-o", generated, cold=cold)
            actual = run("odin", "run", generated, "-file", "-warnings-as-errors")
            if actual != expected:
                raise AssertionError((flags, expected, actual))

    source = (HERE / "main.kvist").read_text()
    app.write_text(source)
    expect(standard, "6 8 true 18")
    print("Typed procedures, eager map and the saved transform agree in standard builds.")

    # Use the same application with only the three definitions replaced.
    before, rest = source.split("(defn score ", 1)
    after = "(def saved " + rest.split("(def saved ", 1)[1]
    rules = """(def score (fun.comp twice add))
(def inside? (fun.every-pred positive? small?))
(def outside? (fun.complement inside?))

"""
    imported = '(import fun "kvist:core")'
    prefix = before.replace("(package main)", "(package main)\n" + imported)
    app.write_text(prefix + rules + after)
    for cli in (standard, extensions):
        expect(cli, "6 8 true 18")
        location = run(cli, "lookup", app, "fun.comp")
        if str(library / "core/functions.kvist") not in location:
            raise AssertionError(location)

    referred = prefix.replace(imported, '(import "kvist:core" :refer [comp every-pred complement])')
    app.write_text(referred + rules.replace("fun.", "") + after)
    for cli in (standard, extensions):
        expect(cli, "6 8 true 18")
    print("Qualified and referred helpers agree with transform comp in both builds.")

    # Only an operand's body changes. Force the same mtime and file size.
    metadata = app.stat()
    original = app.read_text()
    changed = original.replace("(+ n 1)", "(+ n 2)")
    if changed == original:
        raise AssertionError("missing operand")
    for content, expected in ((changed, "8 10 true 24"), (original, "6 8 true 18")):
        app.write_text(content)
        os.utime(app, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
        expect(standard, expected)
        expect(standard, expected, cold=True)
    print("Operand edits and restoration agree with uncached flat and package builds.")

    suite = (HERE.parent / "composition/main.kvist").read_text()
    app.write_text(suite.replace('"../functions"', '"kvist:core"'))
    for cli in (standard, extensions):
        run(cli, "test", app, "--ownership-audit", "--track-memory")
    print("Installed rules preserve evaluation order, single evaluation and short-circuiting.")

    inputs = work / "inputs"
    inputs.mkdir()
    (inputs / "main.kvist").write_text(before.replace("package main", "package inputs"))
    for imp, operand in [('(import r "./inputs")', 'r.add'),
                         ('(import "./inputs" :refer [add])', 'add')]:
        app.write_text(f'(package main)\n{imported}\n{imp}\n(import rules "./inputs")\n'
                       f'(def bad (fun.comp {operand} rules.positive?))\n')
        run(standard, "compile", app, "-o", generated,
            error=f"main.kvist:5:20: comp expects int at {operand} but receives bool")
    print("Incompatible operands point at the original qualified or referred name.")

    app.write_text(referred + "(defn main [] (println 0))")
    forms = ["(def rule (comp twice add))", "(rule 2)",
             "(let [score (comp add twice)] (score 2))",
             "(def rule (comp add unknown))", "(rule 2)",
             "(defn comp [a: int b: int] -> int (* a b))", "(comp 6 7)", "(rule 2)"]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=f)) + "\n"
                       for i, f in enumerate(forms))
    lines = run(standard, "repl", app, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in lines.splitlines()]
    values = [event["text"].strip() for event in events if event["kind"] == "output"]
    ok = [event["success"] for event in events if event["kind"] == "complete"]
    if values != ["6", "5", "6", "42", "6"] or ok != [i != 3 for i in range(len(forms))]:
        raise AssertionError((values, ok, events[-8:]))
    print("Retained functions survive a failed redefinition and a local comp in the REPL.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--standard-compiler", type=Path)
    parser.add_argument("--compiler", type=Path, help="CLI built with experimental extensions")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-installed-composition-") as directory:
        verify(Path(directory).resolve(), args.standard_compiler and args.standard_compiler.resolve(),
               args.compiler and args.compiler.resolve())
