"""Exercise an imported codec and its diagnostics without changing the source tree."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, cli):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if cli is None:
        cli = work / ("kvist.exe" if os.name == "nt" else "kvist")
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(cli),
                        "-define:KVIST_EXPERIMENTAL_DERIVATION=true",
                        "-define:KVIST_EXPERIMENTAL_BUILD_CALL=true"],
                       cwd=ROOT, env=env, check=True, timeout=180)

    def run(*args, fail=False):
        result = subprocess.run([cli, *args], cwd=work, env=env, capture_output=True,
                                text=True, timeout=180)
        log = result.stdout + result.stderr
        if (result.returncode != 0) != fail or "warning[KVO" in log:
            raise RuntimeError(f"Unexpected result for {args}\n{log}")
        return log

    shutil.copytree(HERE / "codec", work / "codec")
    shutil.copytree(HERE / "tests", work / "tests")
    tests = work / "tests/main.kvist"

    def check(status):
        log = run("test", tests, "--track-memory", "--ownership-audit", "--explain-cache")
        for expected in ("Memory tracking is enabled", "Finished 6 tests", "cache: " + status):
            if expected not in log:
                raise RuntimeError(f"Missing {expected!r}\n{log}")

    check("miss")
    check("hit")
    # Keep the library's own import unchanged while selecting a different
    # canonical package alias at the call site.
    source = tests.read_text(encoding="utf-8")
    tests.write_text(source.replace("import data ", "import d ").replace("data.", "d."), encoding="utf-8")
    check("miss")
    print("Six tracked tests passed cold, warm and with a different caller alias.")

    # A name introduced by the key policy collides with a distant native
    # field. The note should point into the model, not the generator.
    model = work / "model"
    model.mkdir()
    (model / "model.kvist").write_text(
        "(package model)\n(defstruct Clash [\n  user-id: i64\n  name: string\n  id: int\n])\n",
        encoding="utf-8")
    caller = work / "main.kvist"
    for generator in ("encoder", "decoder"):
        caller.write_text(
            '(package main)\n(import data "kvist:data")\n(import codec "codec")\n'
            '(import m "model")\n'
            f'(derive codec.{generator} m.Clash convert)\n',
            encoding="utf-8")
        log = run("frontend-check", caller, fail=True)
        for expected in ("main.kvist:5:1:", "duplicate external key :id",
                         "model.kvist:3:3: note: field declared here"):
            if expected not in log:
                raise RuntimeError(f"Missing {expected!r}\n{log}")
    print("Both generators rejected the alias collision and identified its source field.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-records-") as temp:
        verify(Path(temp).resolve(), args.compiler)
