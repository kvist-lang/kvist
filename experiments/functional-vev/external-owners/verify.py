"""Compare live and expired database handles in a pinned Vev invoice application."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check


VEV = "f70d79f96329885cf381e606d22d696701fc221d"
APP = Path("examples/invoicing")
SUITE = APP / "external-owners/main.kvist"
PROBES = {"owner": ("initial", "forwarded"), "writer": ("written", "cleared"), "keeper": ("copy", "prior")}


# The pinned archive changes only at the public Vev boundary. A named
# return specifies one slot, leaving sibling statuses independent.
CONTRACTS = {
    "core.kvist": {
        "(defn empty [memory: ^Memory] -> DB": "[:view memory]",
        "(defn close [memory: ^Memory]": "[:end memory]",
        "(defn at [db: DB t: int] -> [snapshot: DB error: TimeError]": "[:view snapshot db]",
    },
    "edit.kvist": {
        "(defn with [db: DB ops: []Change] -> [snapshot: DB error: Error]": "[:view snapshot db]",
        "(defn retain-recent [memory: ^Memory db: DB limit: int] -> [copy: DB ok: bool]": "[:view copy memory]",
    },
}


def add_contracts(work):
    for name, declarations in CONTRACTS.items():
        path = work / "experiments/functional/vev" / name
        source = path.read_text()
        for header, effect in declarations.items():
            if source.count(header + "\n") != 1:
                raise AssertionError(f"Expected one declaration of {header} in {name}")
            source = source.replace(header + "\n", f"{header} :lifetime {effect}\n")
        path.write_text(source)


def probe(work, env, compiler, source, owner, handle, contracts):
    close = f"(v.close (addr {owner}))"
    if source.count(close) != 1:
        raise AssertionError(f"Expected one close of {owner}")
    start = source.index(close)
    indent = source[source.rfind("\n", 0, start) + 1:start]
    if indent.strip():
        raise AssertionError("Expected close on its own line")
    line = source[:start].count("\n") + 1
    read = f"(println (v.basis {handle}))"
    # Compile exactly the same read on either side of close. Only the
    # original unmodified suite runs, before this loop starts.
    for phase, forms in (("live", (read, close)), ("expired", (close, read))):
        (work / SUITE).write_text(source.replace(close, ("\n" + indent).join(forms)))
        output = work / f"{phase}-{handle}.odin"
        result = subprocess.run([compiler, "compile", SUITE, "--ownership-audit", "-o", output],
                                cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        if contracts and phase == "expired":
            diagnostics = [row for row in log.splitlines() if "warning[" in row or "error[" in row]
            if (len(diagnostics) != 1 or f"{SUITE}:{line + 1}:" not in diagnostics[0]
                    or "[KVO005/" not in diagnostics[0]
                    or result.returncode != int("error[" in diagnostics[0])):
                raise AssertionError(f"Expected only KVO005 at {SUITE}:{line + 1} for {handle}\n{log[:1600]}")
            print(f"{handle} after closing {owner}: {diagnostics[0]}")
            return 1
        if phase == "expired":
            for message in log.splitlines():
                if f"{SUITE}:{line + 1}:" in message and "KVO005" in message:
                    print(f"{handle} after closing {owner}: {message}")
                    return 1
        if result.returncode or "warning[" in log:
            raise RuntimeError(f"Unexpected failure for {phase} {handle}\n{log[:1600]}")
        code = output.read_text().splitlines()
        index = next(i for i, row in enumerate(code) if f"v__close(&{owner})" in row)
        read_line = index + (1 if phase == "expired" else -1)
        if f"v__basis({handle})" not in code[read_line]:
            raise AssertionError(f"The compiler did not emit the {phase} probe for {handle}")
    print(f"{handle} after closing {owner}: no diagnostic")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    parser.add_argument("--contracts", action="store_true",
                        help="Annotate the Vev archive and require KVO005 for every expired read")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-owner-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(["git", "-C", args.vev.resolve(), "archive", VEV,
                                           "experiments/functional", APP], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        if args.contracts:
            add_contracts(work)
            print("Checking five external lifetime declarations")
        compiler = args.compiler.resolve()
        for file, dest in (("main.kvist", SUITE), ("revisions.kvist", APP / "revisions/revisions.kvist")):
            (work / dest).parent.mkdir()
            shutil.copyfile(HERE / file, work / dest)
        check(work, env, compiler, SUITE, "live", 2)
        source = (work / SUITE).read_text()
        results = [probe(work, env, compiler, source, owner, handle, args.contracts)
                   for owner, handles in PROBES.items() for handle in handles]
        print(f"{sum(results)} of {len(results)} expired reads diagnosed (compile only)")


if __name__ == "__main__":
    main()
