"""Compare explicit result pairs with the original record adapter."""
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
        if error is None:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        elif not result.returncode or error not in result.stderr or "defstruct" in result.stderr:
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    tests = work / "tests.odin"
    run(compiler, "test", HERE / "tests/main.kvist", "--track-memory", "--ownership-audit",
        "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Tracked debug and optimized builds preserved partial writes and released managed results.")

    for directory in (HERE / "tests", HERE / "lookup", HERE / "envelope",
                      HERE / "app", HERE / "pair", HERE / "version", HERE.parent / "model",
                      HERE.parent / "printing/output", HERE.parent / "printing/version",
                      ROOT / "experiments/framed-stream/sink"):
        shutil.copytree(directory, work / directory.relative_to(ROOT))
    trial = work / HERE.relative_to(ROOT)
    # Switching the first result between a retained Data reference and
    # a native view must invalidate the client before it reuses cleanup.
    lookup = trial / "lookup/lookup.kvist"
    source = lookup.read_text()
    stamp = lookup.stat()
    edited = source.replace("item: Data", "item: []u8")
    assert len(source) == len(edited) and source != edited
    for content, reason in ((source, None), (edited, "read result 1 (item)"), (source, None)):
        lookup.write_text(content)
        os.utime(lookup, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        for cold in (False, True):
            run(compiler, "test", trial / "tests/main.kvist", "--track-memory", "--ownership-audit",
                cold=cold, error=reason)
    print("Cached and cold consumers rejected a borrowed slot and recovered with tracked Data results.")

    app = trial / "app/main.kvist"
    adapter = trial / "version/version.kvist"
    contract = trial / "pair/pair.kvist"
    output = work / "app.odin"
    expected = "1.12.3 | 1.12.3 | 1.12.3 6 6 6 None None None"

    def compile_app(*options, cold=False, error=None):
        run(compiler, "compile", app, "--ownership-audit", *options, "-o", output, cold=cold, error=error)

    compile_app()
    report = run(compiler, "lifetimes", app, "--calls")
    calls = {r["call"]: r for r in csv.DictReader(report.splitlines(), delimiter="\t") if r["kind"] in ("direct", "selected")}
    pair = calls["pair.print-to"]
    struct = calls["out.print-to"]
    wrapper = calls["pair.report"]
    assert pair["kind"] == struct["kind"] == "selected"
    assert Path(pair["target_file"]).resolve() == adapter.resolve(), pair
    assert Path(struct["target_file"]).resolve() == (trial.parent / "printing/version/version.kvist").resolve()
    code = output.read_text()
    assert "record := " + struct["symbol"] + "(v, dst)" in code
    assert "n, err := " + pair["symbol"] + "(v, dst)" in code
    assert "written, failure := " + wrapper["symbol"] + "(v, dst)" in code
    assert "return " + pair["symbol"] + "(x, dst)" in code
    assert run("odin", "run", output, "-file", "-warnings-as-errors") == expected
    print("Call inspection and emitted code select separate adapters and a direct pair return.")

    # Use substitutions of equal byte length and restore timestamps. A cached
    # implementation must still be checked against an edited signature.
    for file, before, after, reason in (
        (contract, "written: int", "written: u32", "result 1 (written) must be u32, got int"),
        (adapter, "n: int", "n: u32", "result 1 (written) must be int, got u32"),
        (contract, "written: int", "written: ^u8", "print-to result 1 (written) must be a concrete plain value"),
    ):
        source = file.read_text()
        stamp = file.stat()
        assert source.count(before) == 1 and len(before) == len(after)
        for content, error in ((source, None), (source.replace(before, after), reason), (source, None)):
            file.write_text(content)
            os.utime(file, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            for cold in (False, True):
                compile_app("--packages", cold=cold, error=error)
                if not error:
                    assert run("odin", "run", output, "-file", "-warnings-as-errors") == expected
    print("Cold and cached builds rejected incompatible result edits and recovered after restoration.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-named-results-") as directory:
        verify(Path(directory), options.compiler)
