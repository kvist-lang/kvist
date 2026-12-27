"""Run pinned external Kvist libraries and the RunResult adapter without fetching."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
REVISIONS = {
    "cli": "dccb35ac7aa12c609b925a23ba822afb51cc7cba",
    "html": "de88db4d32e04c027d2a228d497bb9bc4a62af32",
    "io": "8e85316c75ded0e4f3d32087e9cabea412f461cf",
    "json": "f7eb1e161dff722e1959cc80ce82f6be0403d2c6",
}
EXE = ".exe" if os.name == "nt" else ""


def snapshot(repos, work):
    """Copy only the pinned sources, including the exact io gitlink from json."""
    def git(name, *args):
        repo = repos / ("kvist-" + name)
        cmd = ["git", "-C", repo, *args]
        result = subprocess.run(cmd, capture_output=True, env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
        if result.returncode:
            raise SystemExit(f"Missing local source in {repo}\n{result.stderr.decode()}")
        return result.stdout

    for name, rev in REVISIONS.items():
        dest = work / ("kvist-" + name)
        (dest / "tests").mkdir(parents=True)
        for path in (f"{name}.kvist", f"tests/{name}-tests.kvist"):
            (dest / path).write_bytes(git(name, "show", f"{rev}:{path}"))
    io_rev = git("json", "rev-parse", REVISIONS["json"] + ":deps/io").decode().strip()
    dep = work / "kvist-json/deps/io"
    dep.mkdir(parents=True)
    (dep / "io.kvist").write_bytes(git("io", "show", f"{io_rev}:io.kvist"))
    for folder in ("lines", "report", "tests", "fixture"):
        shutil.copytree(HERE / folder, work / folder)


def check(work, args):
    snapshot(args.repos, work)
    fixture = work / ("emit-report" + EXE)
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_REPORT_FIXTURE=str(fixture), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    flags = ["--track-memory", "--ownership-audit"]

    def run(*cmd, failure=None):
        p = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True, timeout=120)
        log = p.stdout + p.stderr
        if (failure is None and p.returncode) or (failure and (not p.returncode or failure not in log)):
            raise RuntimeError(f"Unexpected result from {cmd}\n{log}")
        return log

    for mode in ("default", "experimental"):
        compiler = getattr(args, mode)
        env["KVIST_CACHE_DIR"] = str(work / ("cache-" + mode))
        if not compiler:
            compiler = work / (mode + EXE)
            enabled = str(mode == "experimental").lower()
            run("odin", "build", ROOT / "src/cli/kvist",
                "-define:KVIST_EXPERIMENTAL_EXTENSIONS=" + enabled, "-out:" + str(compiler))
        for name in REVISIONS:
            path = work / f"kvist-{name}/tests/{name}-tests.kvist"
            log = run(compiler, "test", path, *flags)
            print(f"{mode} kvist-{name} passed ({log.count('warning[')} warnings)")
        if mode == "default":
            run(compiler, "build", work / "fixture/main.kvist", "--out", fixture)
        else:
            verify_adapter(work, compiler, run, flags)


def verify_adapter(work, compiler, run, flags):
    source = work / "tests/main.kvist"
    graph = work / "adapter.odin"
    command = [compiler, "test", source, *flags, "--explain-cache", "--generated", graph]

    def verify(cache):
        log = run(*command)
        if f"cache: {cache}" not in log:
            raise RuntimeError(log)
        code = graph.read_text()
        receivers = re.findall(r"report__first_failure__kvist_mapping_\d+ :: proc\(rows: ([^)]+)\)", code)
        if "[]string" not in receivers or not any(ty.endswith("cli__RunResult") for ty in receivers):
            raise RuntimeError(f"Expected concrete process and slice receivers, got {receivers}")
        if "warning[KVO005/" in log:
            raise RuntimeError(f"Owned report incorrectly diagnosed as borrowed\n{log}")
        print(f"RunResult adapter passed on {cache} ({log.count('warning[')} warnings)")

    verify("miss")
    verify("hit")
    # Revoking either the entry import or the registration must invalidate
    # the warm graph. Restoring the file recovers the original entry.
    for path, line in [(source, '(import lines "../lines")'),
                       (work / "lines/lines.kvist", "(coll.reducible-from stdout-lines)")]:
        original = path.read_bytes()
        if original.count(line.encode()) != 1:
            raise RuntimeError(f"Expected one {line} in {path}")
        path.write_bytes(original.replace(line.encode(), b""))
        run(*command, failure="expected Reducible receiver, got RunResult")
        path.write_bytes(original)
        verify("hit")

    # Audit one invalid edit at a time without executing it. In each
    # version the selected line still points into the released stdout.
    original = source.read_bytes()
    direct = b"(report.first-failure process)"
    for view in (direct, b"(first-view process)", b"selected", b"hit", b"detail", b"token", b"picked"):
        rendered = b"(report.render " + (direct if view == b"(first-view process)" else view) + b")"
        if original.count(rendered) != 1:
            raise RuntimeError(f"Expected one use of {rendered!r}")
        source.write_bytes(original.replace(rendered, view))
        audit = run(compiler, "frontend-check", source, "--ownership-audit")
        warnings = [line for line in audit.splitlines() if "warning[KVO005/" in line]
        if len(warnings) != 1 or "process.stdout" not in warnings[0]:
            raise RuntimeError(f"Expected a borrowed stdout warning for {view!r}\n{audit}")
    print("Direct, forwarded, eager, fused, split and nested mapcat views were diagnosed before execution")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True, help="directory containing the four Git repositories")
    for mode in ("default", "experimental"):
        parser.add_argument("--" + mode, type=lambda p: Path(p).resolve(),
                            help=f"optional prebuilt {mode} CLI")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-consumers-") as directory:
        check(Path(directory).resolve(), options)
