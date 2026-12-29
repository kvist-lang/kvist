"""Check one public protocol candidate across source tools, compiled code and the REPL."""
import argparse
import csv
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ORDERING = HERE.parent / "core-foundations/ordering"
FLAG = "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"


def check(condition, evidence):
    if not condition:
        raise AssertionError(evidence)


def rows(report):
    return list(csv.DictReader(report.splitlines(), delimiter="\t"))


def verify(work, compiler, standard):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, error=None, stdin=None):
        result = subprocess.run(args, cwd=ROOT, env=env, capture_output=True, text=True,
                                input=stdin, timeout=180)
        if error is None and result.returncode == 0:
            return result.stdout.strip()
        if error and result.returncode > 0 and error in result.stderr:
            return result.stderr
        raise RuntimeError(f"{args!r} returned {result.returncode}, expected {error or 'success'}\n"
                           + result.stdout + result.stderr)

    def build(name, *flags):
        binary = work / name
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors", *flags, "-out:" + str(binary))
        return binary

    compiler = compiler or build("extensions", FLAG)
    standard = standard or build("standard")
    for package in (HERE / "app", HERE / "bridge", ORDERING.parent / "model",
                    ORDERING / "ops", ORDERING / "versions"):
        shutil.copytree(package, work / package.relative_to(HERE.parent))
    app = work / "protocol-candidate/app/main.kvist"
    ordering = work / "core-foundations/ordering"
    ops = ordering / "ops/ops.kvist"
    adapter = ordering / "versions/versions.kvist"
    output = work / "main.odin"

    run(standard, "requirements", ops, error="declaring a protocol requires a compiler built with " + FLAG)
    run(standard, "compile", app, "-o", output, error="kvist:protocols requires a compiler built with " + FLAG)
    for cli in (standard, compiler):
        signature = "(compare [a: $Self b: Self] -> int)"
        doc = run(cli, "doc", app, "ops.Comparable")
        check(f"(defprotocol Comparable {signature})" in doc, doc)
        lookup = rows(run(cli, "lookup", app, "compare"))
        check(any(r["kind"] == "method" and r["signature"] == signature and
                  Path(r["file"]) == ops for r in lookup), lookup)
        xref = run(cli, "xref", app, "ops.compare")
        check(xref == f"{ops}:4:4\tmethod\tops.compare", xref)
        uses = run(cli, "references", ops, "compare", "--root", work)
        check({line.split("\t")[0] for line in uses.splitlines()} ==
              {f"{ops}:7:8", f"{ops}:10:11", f"{app}:18:28"}, uses)
        local = run(cli, "references", app, "compare", "--line", "12", "--column", "4", "--root", work)
        check([line.split("\t")[0] for line in local.splitlines()] == [f"{app}:12:4"], local)
    print("Both source indexes agree on declarations, uses and shadowing. The standard build retains its gate.")

    requirements = rows(run(compiler, "requirements", ops))
    check(any((r["declaration"], r["kind"], r["subject"], r["protocol"]) ==
              ("later", "declared", "T", "Comparable") for r in requirements), requirements)
    calls = rows(run(compiler, "lifetimes", app, "--calls"))
    selected = [r for r in calls if r["kind"] in ("implementation", "selected")]
    check([(r["call"], r["kind"]) for r in selected] ==
          [("ops.later", "implementation"), ("compare", "selected")], calls)
    check(all(Path(r["target_file"]) == adapter and r["declaration"] == "compare-versions"
              for r in selected) and selected[0]["symbol"] == selected[1]["symbol"], selected)
    later, = [r for r in calls if r["kind"] == "direct" and r["call"] == "ops.later"]
    check(Path(later["target_file"]) == ops, later)

    source = app.read_text()
    direct = '(import versions "../../core-foundations/ordering/versions")'
    other = '(import alternate "../../core-foundations/ordering/alternate")'
    alternate = ordering / "alternate/alternate.kvist"
    alternate.parent.mkdir()
    alternate.write_text(adapter.read_text().replace("(package versions)", "(package alternate)"))
    for flags in ([], ["--packages"]):
        command = (compiler, "compile", app, *flags, "--ownership-audit", "-o", output)
        run(*command)
        if not flags:
            code = output.read_text()
            check(code.count(selected[0]["symbol"] + "(a, b)") == 2, code)
            check(later["symbol"] + "(a, b)" in code and "return compare(a, b)" in code, code)
        actual = run("odin", "run", output, "-file", "-warnings-as-errors")
        check(actual == "2 -1 1", actual)

        app.write_text(source.replace(direct, ""))
        missing = run(*command, error="Import the adapter package directly in the entry package")
        check(f"{app}:17:27:" in missing and str(adapter) in missing, missing)
        for imports in (direct + "\n" + other, other + "\n" + direct):
            app.write_text(source.replace(direct, imports))
            run(*command, error=f"duplicate adoption of Comparable for Version at {alternate}:16:1 and {adapter}:16:1")
        app.write_text(source.replace("(compare a b) (local-order", "(compare a 17) (local-order"))
        run(*command, error=f"{app}:18:38: compare argument 2 must match argument 1, expected Version, got int")
        app.write_text(source)
        run(*command)
    print("Flat and package builds agree on concrete calls, typed results, adapter edits and diagnostics.")

    request = {"id": "compare", "op": "eval", "source": "(compare (bridge.release 1) (bridge.release 2))"}
    reply = run(compiler, "repl", app, "--protocol", "jsonl",
                stdin=json.dumps(request) + '\n{"op":"close","id":"end"}\n')
    events = [json.loads(line) for line in reply.splitlines()]
    result = [event for event in events if event["id"] == "compare"]
    check(any(e["kind"] == "complete" and e["success"] for e in result), result)
    check("".join(e["text"] for e in result if e["kind"] == "output").strip() == "-1", result)
    tests = work / "cleanup.odin"
    run(compiler, "test", HERE / "tests/main.kvist", "--track-memory", "--ownership-audit",
        "--generated", tests)
    check(tests.read_text().count("defer delete(updated)") == 1, tests.read_text())
    print("The REPL selects the same comparison. Both array cleanup paths pass with memory tracking.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="CLI built with " + FLAG)
    parser.add_argument("--standard-compiler", type=Path, help="ordinary CLI without extensions")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-protocol-candidate-") as directory:
        verify(Path(directory).resolve(), args.compiler and args.compiler.resolve(),
               args.standard_compiler and args.standard_compiler.resolve())
