"""Check native pattern captures and visibility with an imported union."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent

ESCAPE = """(package tests)
(defn- escaped [] -> {ty}
  (let [owner {owned} :defer
        msg (m.Message :view (m.View {fields}))]
    (match msg (m.Message :view (m.View :{field} value)) value _ {fallback})))
"""
PRIVATE = """(package tests)
(defn- reveal [msg: m.Message] -> int
  (match msg (m.Message :hidden {pattern}) 1 _ 0))
"""


def check(work, env, *command, error=None):
    result = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=180)
    log = result.stdout + result.stderr
    if error:
        if result.returncode <= 0 or error not in log or "probe.kvist:" not in log:
            raise RuntimeError(f"Expected {error}\n{log[:2000]}")
        return
    if (result.returncode or "Finished 7 tests in " not in log or "All tests were successful" not in log
            or "Memory tracking is enabled" not in log
            or any(mark in log for mark in ("+++ leak", "+++ bad free", "warning[KVO", "[WARN "))):
        raise RuntimeError(log[:3000])


def verify(work, cli, library):
    app = work / "client"
    app.mkdir()
    main = app / "main.kvist"
    shutil.copy(HERE / main.name, main)
    shutil.copytree(HERE / "model", app / "model")
    env = dict(os.environ, KVIST_ROOT=str(library), TMPDIR=str(work), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    output = work / "tests.odin"
    command = [cli, "test", main, "--track-memory", "--ownership-audit", "--generated", output]
    check(app, env, *command)
    # Reuse the imported package snapshot while forcing expansion of the client.
    with main.open("a") as stream:
        stream.write("\n;; client edit\n")
    check(app, env, *command)
    check(work, env, "odin", "test", output, "-file", "-o:speed", "-warnings-as-errors",
          "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
          "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'speed'}")
    print("Seven tracked tests passed cold, after a client edit and with optimization.")

    probe = app / "probe.kvist"
    for source, error in (
        (ESCAPE.format(ty="string", owned='(strings.clone "text")', fields="owner nil",
                       field="title", fallback='""'), "returned value depends on `owner`"),
        (ESCAPE.format(ty="[]byte", owned="(make []byte 4)", fields='"" owner',
                       field="bytes", fallback="nil"), "returned value depends on `owner`"),
        (PRIVATE.format(pattern="value"), "member type is private or unavailable"),
        (PRIVATE.format(pattern="_"), "member type is private or unavailable"),
    ):
        probe.write_text(source)
        for flags in ([], ["--packages"]):
            check(app, env, cli, "compile", main, *flags, "--ownership-audit", "-o", work / "bad.odin",
                  error=error)
    print("Both deferred-owner escapes and both private payload patterns rejected flat and packaged.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="capture-") as tmp:
        verify(Path(tmp).resolve(), args.compiler.resolve(), args.library.resolve())
