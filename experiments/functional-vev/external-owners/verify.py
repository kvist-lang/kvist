"""Compare live and expired database handles in a pinned Vev invoice application."""

import argparse
import csv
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


def audit(work, env, compiler, output):
    result = subprocess.run([compiler, "compile", SUITE, "--ownership-audit", "-o", output],
                            cwd=work, env=env, capture_output=True, text=True, timeout=180)
    return result, result.stdout + result.stderr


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
        result, log = audit(work, env, compiler, output)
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


def check_calls(work, env, compiler, source, imported, contracts):
    output = subprocess.check_output([compiler, "lifetimes", SUITE, "--calls"], cwd=work,
                                     env=env, text=True, timeout=180)
    rows = list(csv.DictReader(output.splitlines(), delimiter="\t"))
    if not contracts and any(row["kind"] in ("view", "end") for row in rows):
        raise AssertionError("Unexpected lifetime effects without external owner declarations")

    def expect(expression, kind, detail):
        call = expression[1:].split()[0]
        sites = [(i, text.index(expression) + 2) for i, text in enumerate(source.splitlines(), 1)
                 if expression in text]
        if not sites:
            raise AssertionError(f"Missing call in fixture: {expression}")
        for line, column in sites:
            site = [r for r in rows if r["file"] == str(SUITE) and r["line"] == str(line)
                    and r["column"] == str(column) and r["call"] == call]
            direct = [r["declaration"] for r in site if r["kind"] == "direct"]
            effects = [(r["kind"], r["detail"]) for r in site if r["kind"] in ("view", "end")]
            expected = [(kind, detail)] if contracts else []
            if direct != [call.split(".")[1]] or effects != expected:
                raise AssertionError(f"{SUITE}:{line}:{column}: expected {call} with {expected}, got {site}")

    expect("(v.empty (addr writer))", "view", "result borrows argument 1 (writer)")
    expect("(r.edit db false)", "view", "result may borrow argument 1 (db)")
    expect("(v.retain-recent (addr keeper) written 1)", "view", "result copy borrows argument 1 (keeper)")
    expect("(v.close (addr writer))", "end", "ends lifetime of argument 1 (writer)")
    expect("(v.close (addr keeper))", "end", "ends lifetime of argument 1 (keeper)")
    if imported:
        expect("(r.maybe-close (addr writer) flag)", "end", "may end lifetime of argument 1 (writer)")


def check_conditional_close(work, env, compiler, contracts):
    source = (HERE / "conditional.kvist").read_text()
    imported = "(r.maybe-close (addr writer) flag)"
    read = "(println (v.basis written))"
    close = "(v.close (addr writer))"
    if source.count(imported) != 1 or source.count(read) != 1:
        raise AssertionError("Expected one conditional close and one original revision read")
    if not contracts:
        (work / SUITE).write_text(source)
        check_calls(work, env, compiler, source, imported=True, contracts=False)
        print("No external lifetime effects in the unannotated call report")
        return
    for name, call in (
        ("direct", close),
        ("inline", f"(when flag {close})"),
        ("alternative", f"(if flag {close} {read})"),
        ("imported", imported),
    ):
        live = source.replace(imported, call)
        (work / SUITE).write_text(live)
        output = work / f"{name}-live.odin"
        result, log = audit(work, env, compiler, output)
        if result.returncode or "warning[" in log:
            raise AssertionError(f"Unexpected diagnostic in {name} controls\n{log[:1600]}")
        code = output.read_text()
        for handle in ("written", "copy", "fresh"):
            if f"v__basis({handle})" not in code:
                raise AssertionError(f"Missing {name} control read of {handle}")

        if name in ("direct", "imported"):
            check_calls(work, env, compiler, live, imported=name == "imported", contracts=True)
            print(f"{name} call report matched the view sources and writer close")

        # Opening a fresh view cannot bring back the original revision.
        index = live.rindex(close)
        line = live[:index].count("\n") + 1
        (work / SUITE).write_text(live[:index] + read + "\n    " + live[index:])
        result, log = audit(work, env, compiler, work / f"{name}-expired.odin")
        diagnostics = [row for row in log.splitlines() if "warning[" in row or "error[" in row]
        confidence = "" if name == "direct" else ", conservative"
        expected = f"{SUITE}:{line}:"
        warning = f"warning[KVO005/invalid-borrow-lifetime{confidence}]"
        if (result.returncode or len(diagnostics) != 1 or expected not in diagnostics[0]
                or warning not in diagnostics[0] or "`writer`" not in diagnostics[0]):
            raise AssertionError(f"Expected only {warning} at {expected} for {name}\n{log[:1600]}")
        print(f"{name} close: {diagnostics[0]}")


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
        check_conditional_close(work, env, compiler, args.contracts)


if __name__ == "__main__":
    main()
