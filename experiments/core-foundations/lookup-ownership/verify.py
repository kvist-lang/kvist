"""Check ownership of explicit lookup slots and keep associated results plain."""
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
               KVIST_CACHE_DIR=str(work / ".cache"), TMPDIR=str(work) + os.sep)

    def run(*args, error=None):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, env=env, timeout=180)
        if error is not None:
            if not result.returncode or error not in result.stderr:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        elif result.returncode or "warning[KVO" in result.stderr:
            raise RuntimeError(result.stdout + result.stderr)
        return result.stdout

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))

    tests = work / "tests.odin"
    source = HERE / "main.kvist"
    run(compiler, "test", source, "--ownership-audit", "--track-memory", "--generated", tests)
    run("odin", "test", tests, "-file", "-o:speed", "-warnings-as-errors",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / "tests"))
    print("Tracked hits, stale entries and early exits passed in debug and optimized builds.")

    report = run(compiler, "lifetimes", source, "--calls")
    calls = list(csv.DictReader(report.splitlines(), delimiter="\t"))
    for name in ("q.lookup", "q.forward", "q.download", "q.frame"):
        kind = "selected" if name == "q.lookup" else "implementation"
        adapters = [r for r in calls if r["call"] == name and r["kind"] == kind]
        assert {r["declaration"] for r in adapters} == {"borrowed", "owned"}, adapters
        assert all(Path(r["target_file"]).resolve() == HERE / "cache/cache.kvist" for r in adapters)
        if name in ("q.download", "q.frame"):
            assert all(r["detail"] == f"{name} -> forward -> Lookup.lookup" for r in adapters)
    print("Direct and generic calls trace to both concrete adapters.")

    for package in ("cache", "query"):
        shutil.copytree(HERE / package, work / package)
    adapter = work / "cache/cache.kvist"
    original = adapter.read_text()
    (work / "app").mkdir()
    app = work / "app/main.kvist"
    probe = """(package main)
(import c "../cache")
(import q "../query")
(defn main []
  (let [x (zero c.View)
        [_ _ bytes ok] (q.forward x 7)
        alias (let [view bytes] view)]
    (println (len alias) ok)))
"""
    output = work / "probe.odin"
    for flags in ((), ("--packages",)):
        app.write_text(probe)
        for ty, value in (("Data", "x.headers"), ("[]byte", "x.payload")):
            changed = original.replace("rev: int", "rev: " + ty).replace(
                "(return x.revision x.headers x.payload", f"(return {value} x.headers x.payload")
            adapter.write_text(changed)
            run(compiler, "compile", app, *flags, "-o", output,
                error="associated result 1 (revision) must be a concrete plain value")
        adapter.write_text(original)
        app.write_text(probe.replace("(println (len alias) ok)", "(delete alias)"))
        run(compiler, "compile", app, *flags, "-o", output, error="borrowed protocol slice")
        app.write_text(probe)
        run(compiler, "compile", app, *flags, "--ownership-audit", "-o", output)
        run("odin", "check", output, "-file", "-warnings-as-errors")
    print("Flat and packaged callers reject implicit lifetimes and borrowed cleanup, then recover.")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Run without -O so assertions are enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-lookup-ownership-") as directory:
        verify(Path(directory).resolve(), options.compiler)
