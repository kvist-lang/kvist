"""Compare declaration evidence with static implementations chosen by a caller."""
import argparse
import csv
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / ".cache"), TMPDIR=str(work) + os.sep)

    def run(*args, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, env=env, timeout=180)
        if error:
            assert result.returncode and error in result.stderr, result
            return result.stderr
        if result.returncode or "warning[KVO" in result.stderr:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout

    if compiler is None:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    def inspect(path, *flags):
        output = run(compiler, "requirements", path, *flags)
        rows = list(csv.DictReader(output.splitlines(), delimiter="\t"))
        for row in rows:
            assert row["file"] == str(path), row
        return rows

    def summary(rows):
        return [(r["declaration"], r["kind"], r["subject"], r["protocol"]) for r in rows]

    combined = HERE.parent / "combined/report/report.kvist"
    facts = inspect(combined)
    assert summary(facts) == [(name, kind, "T", protocol)
                              for name in ("write-later", "forward")
                              for kind, protocol in (("declared", "Comparable"), ("inferred", "Printable"))]
    assert facts[-1]["detail"] == "forward -> write-later -> Printable.print-to"
    assert (facts[-1]["target_line"], facts[-1]["target_column"]) == ("7", "4")
    for folder, name in (("lookup-output", "render-entry"), ("requirements", "render-by")):
        report = HERE.parent / folder / "report/report.kvist"
        rows = inspect(report)
        assert summary(rows) == [(name, "declared", "C", "Lookup"), (name, "inferred", "V", "Printable")]
        assert rows[-1]["detail"] == name + " -> out.render -> Printable"
        assert all(row["target_file"] == str(report) for row in rows)

    # Resolve an unsaved caller against its real sibling and two independent
    # protocols with identical leaf names. Keep both the path and byte columns.
    for pkg in ("a", "b"):
        (work / pkg).mkdir()
        (work / pkg / (pkg + ".kvist")).write_text(
            f"(package {pkg})\n(defprotocol Rated (rate [x: $Self] -> int))\n")
    app = work / "app"
    app.mkdir()
    helper = app / "helper.kvist"
    helper.write_text('(package app)\n(import b "../b")\n(defn grade [x: $T] -> int (b.rate x))\n')
    path = app / "main.kvist"
    original = "(package app)\n(defn saved [] -> int 0)\n"
    path.write_text(original)
    snapshot = work / "buffer"
    line = '(defn text [] -> string "ø") (defn score [x: (a.Rated $X)] -> int (+ (grade x) (a.rate x)))'
    snapshot.write_text('(package app)\n(import a "../a")\n' + line + '\n')
    assert not inspect(path)
    overlay = inspect(path, "--source", snapshot)
    assert summary(overlay) == [("score", "declared", "X", "a.Rated"), ("score", "inferred", "X", "b.Rated")], overlay
    assert int(overlay[0]["column"]) == line.encode().index(b"score") + 1
    assert int(overlay[0]["target_column"]) == line.encode().index(b"a.Rated") + 1
    assert Path(overlay[1]["target_file"]) == helper and overlay[1]["target_line"] == "3"
    snapshot.write_text("(defn broken [")
    diagnostic = run(compiler, "requirements", path, "--source", snapshot, error=str(path))
    assert str(snapshot) not in diagnostic
    assert path.read_text() == original and not inspect(path)
    print("Checked receiver and item requirements, qualified names, unsaved imports and source evidence.")

    source = HERE / "main.kvist"
    generated = work / "tests.odin"
    run(compiler, "test", source, "--ownership-audit", "--track-memory", "--generated", generated)
    code = generated.read_text()
    assert "c__at_index, stock" in code and "c__find_sku, stock" in code and "return print_units(" in code
    calls = list(csv.DictReader(run(compiler, "lifetimes", source, "--calls").splitlines(), delimiter="\t"))
    selected = {(r["call"], r["declaration"]) for r in calls if r["kind"] == "selected"}
    assert {("q.at", "at-index"), ("q.by-sku", "find-sku")} <= selected
    assert sum(r["call"] == "report.render-by" and r["declaration"] == "print-units" for r in calls) == 4
    print("Checked a static lookup by index or SKU followed by the same product printer.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-requirements-") as folder:
        verify(Path(folder).resolve(), options.compiler.resolve() if options.compiler else None)
