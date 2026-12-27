"""Compare explicit defaults in both compiler modes, optionally on pinned applications."""

import argparse
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, repos):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cwd=work, cold=False, failure=None):
        result = subprocess.run(args, cwd=cwd, env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env,
                                capture_output=True, timeout=300)
        if bool(result.returncode) != bool(failure) or (failure and failure not in result.stderr):
            raise RuntimeError(f"{args}: {result.stderr[-1600:]}")
        return result

    standard, strict = work / "standard", work / "strict"
    for binary, flags in ((standard, []), (strict, ["-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=false"])):
        run("odin", "build", "src/cli/kvist", "-out:" + str(binary), *flags, cwd=ROOT)

    # Both binaries share the cache. The strict compiler must still reject
    # a previously compiled case without a fallback in a dependency.
    library = work / "model/model.kvist"
    library.parent.mkdir()
    original = b"""(package model)
(defenum Stage [Ready Done])
(defn rank [s: Stage] -> int (case s .Ready 1 .Done 2))
"""
    library.write_bytes(original)
    client = work / "app/main.kvist"
    client.parent.mkdir()
    client.write_text('(package main)\n(import m "../model")\n(defn main [] (println (m.rank .Done)))\n', encoding="utf-8")
    out = work / "main.odin"
    for flags in ([], ["--packages"]):
        args = ("compile", client, "-o", out, *flags)
        run(standard, *args)
        run(strict, *args, failure=b"followed by default")
        run(standard, *args)
        if run("odin", "run", out, "-file").stdout.strip() != b"2":
            raise RuntimeError("wrong result after a rejected compilation")
    library.write_bytes(original.replace(b".Done 2))", b".Done 2 0))"))
    print("Shared-cache rejection and recovery passed for flat and separate packages.", flush=True)

    def compare(app, source):
        def compile_output(binary):
            mapping = work / "source.map"
            p = run(binary, "compile", source, "--ownership-audit", "--map", mapping, "-o", out,
                    cwd=app, cold=True)
            return out.read_bytes(), mapping.read_bytes(), p.stderr

        before, after = compile_output(strict), compile_output(standard)
        for part, left, right in zip(("Odin", "source map", "diagnostics"), before, after):
            if left != right:
                raise RuntimeError(f"{app.name} changed {part} when enabling exhaustive cases")
        print(f"{app.name}: {len(after[0])} bytes of Odin, map and diagnostics unchanged.", flush=True)

    compare(client.parent, client)
    if repos:
        # Reuse the pinned, source-only snapshots. No application is launched.
        apps = HERE.parent / "static-extensions"
        snapshot = runpy.run_path(str(apps / "applications/verify.py"))["snapshot"]
        compare(snapshot(repos, work, "kimen"), "src/main.kvist")
        compare(snapshot(repos, work, "vev"), "src/vev_cli/main.kvist")
        ro = work / "ro"
        ro.mkdir()
        runpy.run_path(str(apps / "ro/verify.py"))["snapshot"](
            repos / "ro/ro-agent-ops", repos / "temporal-sdk-odin", ro)
        compare(ro, "src/native_client/main.kvist")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, help="Local projects directory for Kimen, Vev, Ro and temporal-sdk-odin")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-case-migration-") as temp:
        verify(Path(temp).resolve(), args.repos)
