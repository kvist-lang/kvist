"""Exercise Printable in a private cache and check both emitted call sites."""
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
        result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error is None:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        elif not result.returncode or error not in result.stderr:
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    tests = work / "tests.odin"
    run(compiler, "test", HERE / "tests/main.kvist", "--track-memory", "--ownership-audit",
        "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
        "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        "-out:" + str(work / "tests"))
    print("Printable passed memory-tracked debug and optimized tests.")

    for directory in (HERE / "output", HERE / "version", HERE.parent / "model",
                      ROOT / "experiments/framed-stream/sink"):
        shutil.copytree(directory, work / directory.relative_to(ROOT))
    trial = work / HERE.relative_to(ROOT)
    app = trial / "main.kvist"
    client = (HERE / "main.kvist").read_text()
    app.write_text(client)
    adapter = trial / "version/version.kvist"
    source = adapter.read_text()
    stat = adapter.stat()
    generated = work / "app.odin"

    def compile_app(*options, cold=False, error=None):
        run(compiler, "compile", app, *options, "-o", generated, cold=cold, error=error)

    compile_app()
    report = run(compiler, "lifetimes", app, "--calls")
    calls = {r["call"]: r for r in csv.DictReader(report.splitlines(), delimiter="\t") if r["kind"] in ("direct", "selected")}
    printer = calls["out.print-to"]
    render = calls["out.render"]
    assert printer["kind"] == "selected" and printer["declaration"] == "print-version", printer
    assert render["kind"] == "direct" and render["declaration"] == "render", render
    assert Path(printer["target_file"]).resolve() == adapter.resolve(), printer

    def check_program(expected):
        code = generated.read_text()
        assert printer["symbol"] + "(current, dst)" in code
        assert printer["symbol"] + "(x, dst)" in code
        assert render["symbol"] + "(previous," in code
        actual = run("odin", "run", generated, "-file", "-warnings-as-errors")
        assert actual == expected, (actual, expected)

    check_program("1.2.3 -> 4.5.6")
    for separator in (".", "-", "."):
        adapter.write_text(source.replace('"."', f'"{separator}"'))
        os.utime(adapter, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, False, True):
            compile_app("--packages", cold=cold)
            check_program("1.2.3 -> 4.5.6".replace(".", separator))
    print("Flat, cached and uncached builds called the selected printer across adapter edits.")

    app.write_text(client.replace('(import vprint "version")', ''))
    for cold in (False, True):
        compile_app("--packages", cold=cold, error="expected Printable receiver, got Version")
    app.write_text(client)
    adapter.write_text(source.replace("dst: io.Writer", "dst: int"))
    for cold in (False, True):
        compile_app("--packages", cold=cold, error="argument 2 must be io.Writer")
    print("Missing adapters and incompatible writer parameters failed during Kvist compilation.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda name: Path(name).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-printing-") as path:
        verify(Path(path), args.compiler)
