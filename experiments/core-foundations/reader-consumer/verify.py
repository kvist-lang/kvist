"""Check the line consumer under tracking and exercise its stdin command."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)

    def run(*args, stdin=b"", status=0):
        result = subprocess.run(args, cwd=work, capture_output=True, input=stdin, env=env, timeout=180)
        if result.returncode != status or b"KVO008" in result.stderr:
            raise RuntimeError(f"{args}: {result.returncode}\n{result.stdout!r}\n{result.stderr!r}")
        return result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    generated = work / "tests.odin"
    run(compiler, "test", HERE / "main.kvist", "--ownership-audit", "--track-memory",
        "--generated", generated)
    run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Tracked debug and optimized tests passed for fresh and reused buffers.")

    for options in ((), ("--packages",)):
        output = work / "head.odin"
        binary = work / "head"
        run(compiler, "compile", HERE / "head/main.kvist", "--ownership-audit", *options,
            "-o", output)
        run("odin", "build", output, "-file", "-warnings-as-errors", "-out:" + str(binary))
        for lines in ([], [b"last"], [b"\n", b"a\r\n", b"\x00\xff\n", b"last"],
                      [b"x" * 4095 + b"\n", b"y" * 8192 + b"\n", b"z\n"],
                      [b"x" * 4095 + "ø\n".encode(), b"tail"]):
            for count in range(len(lines) + 2):
                actual = run(binary, str(count), stdin=b"".join(lines))
                assert actual == b"".join(lines[:count]), (options, count, len(actual))
        for args in ((), ("-1",), ("abc",), ("1", "2")):
            assert run(binary, *args, stdin=b"ignored", status=2) == b""
    print("Flat and packaged commands agreed on LF, CRLF, binary input, split UTF-8 and long lines.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-reader-consumer-") as directory:
        verify(Path(directory).resolve(), options.compiler)
