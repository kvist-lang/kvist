"""Compare two local compilers on pinned sources without running application code."""

from pathlib import Path
import runpy
import subprocess

APPS = Path(__file__).resolve().parent / "static-extensions"


def compare_applications(repos, work, env, before, after):
    def compare(app, source):
        def emit(binary):
            mapping, out = work / "source.map", work / "main.odin"
            p = subprocess.run([binary, "compile", source, "--ownership-audit", "--map", mapping, "-o", out],
                               cwd=app, env=dict(env, KVIST_NO_COMPILE_CACHE="1"),
                               capture_output=True, timeout=300)
            if p.returncode:
                raise RuntimeError(f"{binary.name} failed on {source}: {p.stderr[-1600:]}")
            return out.read_bytes(), mapping.read_bytes(), p.stderr, p.stdout

        a, b = emit(before), emit(after)
        for part, left, right in zip(("Odin", "source map", "diagnostics", "stdout"), a, b):
            if left != right:
                raise RuntimeError(f"{app.name}/{source} changed {part} between {before.name} and {after.name}")
        print(f"{app.name}/{source}: {len(b[0])} bytes of Odin, map and diagnostics unchanged.", flush=True)

    snapshot = runpy.run_path(str(APPS / "applications/verify.py"))["snapshot"]
    compare(snapshot(repos, work, "kimen"), "src/main.kvist")
    vev = snapshot(repos, work, "vev")
    compare(vev, "src/vev_cli/main.kvist")
    compare(vev, "src/vev_tests/managed_ownership_test.kvist")
    ro = work / "ro"
    ro.mkdir()
    runpy.run_path(str(APPS / "ro/verify.py"))["snapshot"](
        repos / "ro/ro-agent-ops", repos / "temporal-sdk-odin", ro)
    compare(ro, "src/native_client/main.kvist")
