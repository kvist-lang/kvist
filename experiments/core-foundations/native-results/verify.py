"""Check native slice lifetimes across protocol selection and package edits."""
import argparse
import csv
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is not None:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    tests = work / "tests.odin"
    run(compiler, "test", HERE / "main.kvist", "--ownership-audit", "--track-memory",
        "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Direct calls and generic forwarding passed tracked debug and optimized tests.")

    for package in ("reader", "buffers", "app"):
        shutil.copytree(HERE / package, work / package)
    app = work / "app/main.kvist"
    adapter = work / "buffers/buffers.kvist"
    output = work / "probe.odin"
    run(compiler, "compile", app, "--ownership-audit", "-o", output)
    report = run(compiler, "lifetimes", app, "--calls")
    calls = {r["call"]: r for r in csv.DictReader(report.splitlines(), delimiter="\t") if r["kind"] in ("direct", "selected")}
    selected, relay = calls["r.read"], calls["r.relay"]
    assert selected["kind"] == "selected" and selected["declaration"] == "borrow", selected
    assert Path(selected["target_file"]).resolve() == adapter, selected
    code = output.read_text()
    assert "a, ok := " + selected["symbol"] + "(input)" in code
    assert "c, valid := " + relay["symbol"] + "(input)" in code
    assert "return " + selected["symbol"] + "(x)" in code
    print("The direct and twice-forwarded calls select the same adapter.")

    # Keep the receiver, signatures, consumer source, byte length and timestamp
    # fixed. Only the adapter body changes who owns the first result.
    original = adapter.read_text()
    stamp = adapter.stat()
    borrowed = "(return x.items x.ok)"
    fresh = "(return (make []int 3) x.ok)"
    mixed = "(return (if x.ok x.items (make []int 3)) x.ok)"
    assert original.count(borrowed) == 1
    view_case = (borrowed, "7 8 0 0 0")
    for body, expected in (view_case, (fresh, "3 4 2 2 0"), view_case, (mixed, None), view_case):
        adapter.write_text(original.replace(borrowed, body.ljust(len(mixed))))
        os.utime(adapter, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        if expected:
            # The signature and receiver stay fixed throughout. Inspect the
            # declaration and each call after the body-only change.
            fact = "result-owned=0" if body == fresh else "result-borrowed=0:0"
            symbols = run(compiler, "symbols", adapter)
            assert any(line.startswith("proc\tborrow\t") and fact in line for line in symbols.splitlines()), symbols
            report = run(compiler, "lifetimes", app, "--calls")
            rows = list(csv.DictReader(report.splitlines(), delimiter="\t"))
            for name, label in (("r.read", "out"), ("r.relay", "values")):
                facts = [(r["kind"], r["detail"]) for r in rows
                         if r["call"] == name and r["kind"] in {"owned", "borrow", "uncertain"}]
                wanted = (("owned", f"result {label} requires delete") if body == fresh else
                          ("borrow", f"result {label} borrows argument 1 (input)"))
                assert facts == [wanted], (name, facts, wanted)
        for options in ((), ("--packages",)):
            for cold in (False, False, True):
                run(compiler, "compile", app, "--ownership-audit", *options, "-o", output,
                    cold=cold, error=None if expected else "cannot prove slice ownership")
                if expected:
                    actual = run("odin", "run", output, "-file", "-warnings-as-errors",
                                 "-out:" + str(work / "probe"))
                    assert actual == expected, (body, options, cold, expected, actual)
    print("Flat and packaged consumers followed ownership changes, rejection and restoration.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-native-results-") as directory:
        verify(Path(directory).resolve(), options.compiler)
