"""Compare guarded field lifetimes, generated Odin and tracked Vev-shaped runs."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]


def variants():
    explicit = (HERE / "main.kvist").read_text()
    yield "explicit", explicit
    inferred = explicit
    for release in ("\n      (release partial)", "\n    (release candidate)"):
        if inferred.count(release) != 1:
            raise RuntimeError(f"expected one {release.strip()} in fixture")
        inferred = inferred.replace(release, "")
    yield "inferred", inferred
    yield "nested", (HERE / "nested/main.kvist").read_text()
    yield "moved", (HERE.parent / "replacement/moved/main.kvist").read_text()
    yield "grouped", (HERE.parent / "replacement/grouped/main.kvist").read_text()


def check_guards(report):
    rows = [line.split("\t") for line in report.splitlines()[1:]]
    for name, condition, transfer in (
        ("partial", "(not (populate! (addr partial) ok))", "false"),
        ("candidate", "hit?", "true"),
    ):
        for field in ("items", "flags"):
            local = f"{name}.{field}"
            for kind, branch in (("transfer", transfer),
                                 ("cleanup-needed", "true" if transfer == "false" else "false")):
                details = [r[8] for r in rows if r[4] == local and r[7] == kind]
                guard = rf"\[{re.escape(condition)} at \d+:\d+ {branch}\]"
                if len(details) != 1 or not re.search(guard, details[0]):
                    raise RuntimeError(f"{local} {kind} expected {guard}, got {details}")


def check_code(code, variant):
    def once(fragment):
        if code.count(fragment) != 1:
            raise RuntimeError(f"{variant} expected one {fragment}")

    if variant == "nested":
        once("delete(column.items)")
        once("delete(rel.columns)")
        for owner in ("partial", "skipped", "failed", "hit"):
            once(f"release({owner})")
        if not code.index("delete(column.items)") < code.index("delete(rel.columns)"):
            raise RuntimeError("expected nested cleanup before column storage")
        return
    if variant == "moved":
        once("column^.values = values")
        for field in ("ints", "flags", "values"):
            once(f"delete(column^.{field})")
            once(f"defer delete(column.{field})")
        if "delete(values)" in code:
            raise RuntimeError("the moved buffer was released locally")
        return
    grouped = variant == "grouped"
    owners = ("old", "changed") if grouped else ("skipped", "failed", "hit")
    for owner in owners:
        for field in (("items", "flags", "weights") if grouped else ("items", "flags")):
            once(f"defer delete({owner}.{field})")
    if grouped:
        return
    once("defer delete(scratch)")
    if variant == "explicit":
        once("release(partial)")
        once("release(candidate)")
        return
    for field in ("items", "flags"):
        partial = f"delete(partial.{field})"
        candidate = f"delete(candidate.{field})"
        once(partial)
        once(candidate)
        if not (code.index(": Row = empty_row()") < code.index(partial)
                < code.index("return kvist_thread_") < code.index("return partial, true")
                < code.index("return candidate") < code.index(candidate)
                < code.index("return fresh(2)")):
            raise RuntimeError(f"unexpected cleanup order for {field}")


def check(compiler, work):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    for variant, source in variants():
        directory = work / variant
        directory.mkdir()
        path = directory / "main.kvist"
        path.write_text(source)
        generated = work / f"{variant}.odin"
        p = subprocess.run([compiler, "test", path, "--generated", generated,
                            "--track-memory", "--ownership-audit"], cwd=work, env=env,
                           capture_output=True, text=True, timeout=120)
        log = p.stdout + p.stderr
        if (p.returncode or "Memory tracking is enabled" not in log or "Finished 1 test " not in log
                or any(marker in log for marker in ("warning[KVO", "+++ leak", "[WARN "))):
            raise RuntimeError(log)
        check_code(generated.read_text(), variant)
        if variant == "inferred":
            check_guards(subprocess.check_output(
                [compiler, "lifetimes", path, "--locals"], cwd=work, env=env, text=True, timeout=120))
        print(f"{variant} passed with tracked memory and verified cleanup")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve(), required=True)
    with tempfile.TemporaryDirectory(prefix="kvist-producer-") as work:
        check(parser.parse_args().compiler, Path(work).resolve())
