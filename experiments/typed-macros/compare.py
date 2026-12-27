"""Compare example compilations with and without typed macros."""

import argparse
import difflib
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def compare(work, baseline):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_NO_COMPILE_CACHE="1",
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)

    def build(name, *flags):
        compiler = work / name
        subprocess.run(["odin", "build", "src/cli/kvist", "-warnings-as-errors", *flags,
                        "-out:" + str(compiler)], cwd=ROOT, env=env, check=True, timeout=180)
        return compiler

    def compile_example(compiler, path):
        result = subprocess.run([compiler, "compile", path], cwd=ROOT, env=env,
                                capture_output=True, timeout=120)
        if result.returncode:
            raise RuntimeError(f"{compiler} failed on {path}\n{result.stderr.decode(errors='replace')}")
        return result.stdout, result.stderr

    before = baseline or build("default")
    after = build("typed", "-define:KVIST_EXPERIMENTAL_TYPED_MACROS=true")
    paths = sorted(p.relative_to(ROOT) for p in (ROOT / "examples").rglob("*.kvist")
                   if "(package main)" in p.read_text(encoding="utf-8"))
    if not paths:
        raise RuntimeError("No main packages found")
    for path in paths:
        original = compile_example(before, path)
        enabled = compile_example(after, path)
        for name, a, b in zip(("Odin", "diagnostics"), original, enabled):
            if a != b:
                diff = difflib.diff_bytes(difflib.unified_diff, a.splitlines(True), b.splitlines(True))
                raise RuntimeError(f"{name} changed for {path}\n" +
                                   b"".join(diff)[:2000].decode(errors="replace"))
    print(f"Identical Odin and diagnostics for all {len(paths)} example programs.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=lambda p: Path(p).resolve(),
                        help="Compare against an existing Kvist compiler")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-compare-") as tmp:
        compare(Path(tmp).resolve(), options.baseline)
