"""Exercise the complete framed stream and the lifetime of its reusable buffer."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from verify_command import verify as verify_command

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False, reject=None):
        result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if reject is not None:
            if result.returncode and reject in result.stderr:
                return
            raise RuntimeError(f"expected rejection containing {reject!r}\n{result.stderr}")
        if result.returncode:
            raise RuntimeError(f"{args[0]} failed\n{result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    for suite in ("decoder-tests", "sink-tests", "delivery-tests"):
        generated = work / (suite + ".odin")
        run(compiler, "test", HERE / suite / "main.kvist", "--track-memory",
            "--ownership-audit", "--generated", generated)
        run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
            "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-out:" + str(work / suite))
        print(suite, "passed with memory tracking in debug and optimized builds")

    calls = run(compiler, "lifetimes", HERE / "delivery/delivery.kvist", "--calls")
    assert any("\trecords\tborrow\tfeed\t" in row and row.endswith(
        "\tframes__feed\t[]byte from s.buffer until next feed, finish or close")
        for row in calls.splitlines()), calls

    for app in ("measure", "unpack"):
        generated = work / (app + ".odin")
        run(compiler, "compile", HERE / app / "main.kvist", "--packages",
            "--ownership-audit", "-o", generated)
        run("odin", "build", generated, "-file", "-warnings-as-errors",
            "-o:speed", "-out:" + str(work / app))

    source = (work / "measure.odin").read_text()
    for statement in ("for kvist_item in kvist_source {", "frames__feed(",
                      "score(kvist_item)", "frames__close("):
        assert source.count(statement) == 1, statement
    measured = run(work / "measure")
    assert measured.splitlines()[1:] == [
        "manual 4096 481280 10240 0 0 None",
        "projected 4096 481280 10240 0 0 None",
        "manual-short 4095 481265 10239 0 0 Truncated",
        "projected-short 4095 481265 10239 0 0 Truncated",
    ], measured
    print(measured)
    verify_command(work / "unpack")

    # Keep the signature, timestamp and file size stable. An imported body
    # is part of the proof even if the public interface stays identical.
    root = work / "framed-stream"
    for name in ("frames", "sink", "delivery", "unpack"):
        shutil.copytree(HERE / name, root / name)
    shutil.copytree(HERE.parent / "open-transforms/input", work / "open-transforms/input")
    sink = root / "sink/sink.kvist"
    safe = sink.read_text().replace("(let [stalls 0]", "(discard (len payload))\n  (let [stalls 0]")
    safe += "\n(defvar saved: []byte nil)\n"
    unsafe = safe.replace("(discard (len payload))", "(set! saved payload)".ljust(23))
    assert safe != unsafe and len(safe) == len(unsafe)
    sink.write_text(safe)
    original = sink.stat()
    compile_app = (compiler, "compile", root / "unpack/main.kvist", "--packages",
                   "--ownership-audit", "-o", work / "probe.odin")
    run(*compile_app)
    run(*compile_app)
    sink.write_text(unsafe)
    os.utime(sink, ns=(original.st_atime_ns, original.st_mtime_ns))
    for cold in (False, True):
        run(*compile_app, cold=cold, reject="borrowed library view")
    sink.write_text(safe)
    run(*compile_app)
    print("Warm and cold builds both rejected a writer that retained the payload.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="Kvist built with experimental extensions")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-frames-") as path:
        verify(Path(path), args.compiler.resolve() if args.compiler else None)
