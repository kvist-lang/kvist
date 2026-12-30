"""Compare Vev's two approval arguments with a native union in the invoice CLI."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "2eccc472c97ed956fe926b8d7f778b0933c23bcb"
PAGE_WARNING = "durable/pages/read.kvist:52:43: warning[KVO008/automatic-cleanup-not-proven, conservative]"


def run(work, env, *command, status=0):
    result = subprocess.run(command, cwd=work, env=dict(env, PWD=str(work)), text=True, capture_output=True, timeout=300)
    log = result.stdout + result.stderr
    warnings = [line for line in log.splitlines() if "warning[" in line]
    if (result.returncode != status or any(msg in log for msg in ("+++ leak", "+++ bad free", "[WARN "))
            or (warnings and (len(warnings) != 1 or PAGE_WARNING not in warnings[0]))):
        raise RuntimeError(f"{command} returned {result.returncode}\n{log[:4000]}")
    if warnings:
        print("Known file-handle warning at durable/pages/read.kvist:52")
    return log.strip()


def check_cli(app, env, compiler, label):
    work = app.parents[1]
    generated = work / f"{label}.odin"
    run(app, env, compiler, "compile", "main.kvist", "--ownership-audit", "-o", generated)
    source = (app / "main.kvist").read_text()
    lines = sum(bool(line.strip()) and not line.lstrip().startswith(";") for line in source.splitlines())
    print(f"{label}: {lines} code lines in main.kvist")
    if label == "request":
        code = generated.read_text()
        decision = code.partition("\ndecide :: proc(")[2].partition("\n}")[0]
        if decision.count("switch ") != 1 or code.count("decide(request, expected)") != 2:
            raise RuntimeError("Expected both commands to call one shared decision with one native switch")
    for mode, option in (("debug", "-debug"), ("speed", "-o:speed")):
        binary = work / f"{label}-{mode}"
        run(work, env, "odin", "build", generated, "-file", option, "-warnings-as-errors", f"-out:{binary}")
        log = run(work, env, "bash", app / "check.sh", binary, work)
        if "ordered batch passed" not in log:
            raise RuntimeError(log)
        # Pass a real empty argument to each command. An omitted argument is a usage error.
        journal = work / f"{label}-{mode}.vev"
        run(work, env, binary, "init", journal)
        run(work, env, binary, "migrate", journal)
        before = journal.read_bytes()
        for args in (("issue", journal, "100", "300", "12500"), ("transfer", journal, "100", "201")):
            if run(work, env, binary, *args, "", status=1) != "Stale" or journal.read_bytes() != before:
                raise RuntimeError(f"Empty receipt changed the outcome or journal of {args[0]}")
        print(f"{label} {mode}: Vev process checks and empty receipts passed")


def check_memory(app, env, compiler):
    work = app.parents[1]
    shutil.copy(HERE / "checks.kvist", app)
    generated = work / "checks.odin"
    for mode, command in (
        ("debug", [compiler, "test", "main.kvist", "--track-memory", "--ownership-audit", "--generated", generated]),
        ("speed", ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                   "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'checks'}"]),
    ):
        log = run(app, env, *command)
        if not all(s in log for s in ("Finished 2 tests in ", "All tests were successful", "Memory tracking is enabled")):
            raise RuntimeError(log)
        print(f"request {mode}: two tracked tests passed in the CLI package")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="requests-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(["git", "-C", args.vev.resolve(), "archive", VEV,
                                           "experiments/functional", "examples/invoicing"], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        app = work / "examples/invoicing"
        compiler = args.compiler.resolve()
        print(f"Vev {VEV}")
        check_cli(app, env, compiler, "original")
        run(work, env, "git", "apply", HERE / "request.patch")
        check_cli(app, env, compiler, "request")
        check_memory(app, env, compiler)


if __name__ == "__main__":
    main()
