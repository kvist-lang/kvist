"""Compare stock and per-call checked readers in isolated compiler copies."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
READERS = ("validate", "decode", "validate-strict", "decode-strict")
OPTION = ":integers :checked"


def opt_in(source):
    # Exercise the same ownership, shape and target-width cases under both
    # policies. These wrappers only append the literal pair after any path.
    macros = []
    for reader in READERS:
        source = source.replace(f"(data.{reader} ", f"(checked-{reader} ")
        macros.append(f"(defmacro- checked-{reader} [ty source & path] "
                      f"`(data.{reader} ~ty ~source ~@path {OPTION}))")
    marker = "(def checked? false)"
    if source.count(marker) != 1:
        raise ValueError("missing unique reader expectation in fixture")
    return source.replace(marker, "(def checked? true)\n" + "\n".join(macros))


def check_cache(work, cli, run):
    shutil.copytree(HERE / "imported", work / "imported")
    reader = work / "imported/readers/main.kvist"
    stat = reader.stat()
    pieces = reader.read_text().split(OPTION)
    if len(pieces) != len(READERS) + 1:
        raise ValueError("expected one option on each reader")
    # Toggle each operation independently in an imported package, leaving
    # the caller and all signatures untouched. Restore the first cache key.
    seen = set()
    for mask in (0, 1, 0, 2, 0, 4, 0, 8, 0, 15, 0):
        bits = [bool(mask & (1 << i)) for i in range(len(READERS))]
        code = pieces[0] + "".join((OPTION if flag else " " * len(OPTION)) + suffix
                                  for flag, suffix in zip(bits, pieces[1:]))
        reader.write_text(code)
        os.utime(reader, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        if reader.stat().st_size != stat.st_size or reader.stat().st_mtime_ns != stat.st_mtime_ns:
            raise RuntimeError("could not keep the imported source metadata constant")
        expected = " ".join("false" if checked else "true" for checked in bits)
        for status in ("hit" if mask in seen else "miss", "hit"):
            p = run(cli, "run", "imported/main.kvist", "--ownership-audit", "--explain-cache")
            if p.stdout.strip() != expected or f"cache: {status}:" not in p.stderr:
                raise RuntimeError(f"expected {status} and {expected}\n{p.stdout}\n{p.stderr}")
        seen.add(mask)
        args = (cli, "compile", "imported/main.kvist", "--ownership-audit")
        warm = run(*args).stdout
        if warm != run(*args, cold=True).stdout or warm.count("i64(max(u8))") != sum(bits):
            raise RuntimeError(f"inconsistent checks in generated Odin for {mask}")
    print("All four reader edits, combined edit and restored cache entry agree with fresh builds.")


def check_options(work, cli, run):
    folder = work / "invalid"
    folder.mkdir()
    entry = folder / "main.kvist"
    cases = (
        (":integers", "requires the literal :checked"),
        ("[:request] :integers", "requires the literal :checked"),
        (":integers :unchecked", "requires the literal :checked"),
        (":integers mode", "requires the literal :checked"),
        ("[:request] :integer :checked", "expected :integers :checked"),
        (f"{OPTION} {OPTION}", "optional :integers :checked"),
        (f"{OPTION} [:request]", "optional :integers :checked"),
    )
    for name in READERS:
        pattern = "item err ok" if name.startswith("decode") else "err ok"
        for tail, issue in cases:
            entry.write_text(f"""(package main)
(import data "kvist:data")
(defstruct Row [x: u8])
(defn probe [source: Data mode: Data] -> bool
  (let [[{pattern}] (data.{name} Row source {tail})] ok))""")
            run(cli, "compile", entry, "-o", folder / "invalid.odin", issue=issue)
    print(f"Rejected {len(READERS) * len(cases)} malformed reader options on the original call line.")


def compare(work, candidate):
    work.mkdir()
    shutil.copytree(ROOT / "src", work / "src")
    env = dict(os.environ, KVIST_ROOT=str(work / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), GIT_CEILING_DIRECTORIES=str(work.parent))
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "KVIST_NO_COMPILE_CACHE"):
        env.pop(key, None)

    def run(*args, cold=False, issue=None):
        result = subprocess.run(args, cwd=work, env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env,
                                text=True, timeout=180, capture_output=True)
        log = result.stdout + result.stderr
        if issue:
            if result.returncode <= 0 or issue not in log or "main.kvist:5:" not in log:
                raise RuntimeError(f"expected {issue}\n{log[-1500:]}")
        elif result.returncode or any(mark in log for mark in ("[WARN ", "+++ leak", "warning[KVO")):
            raise RuntimeError(f"{args}\n{log[-2000:]}")
        return result

    def tracked(entry, count):
        result = run(cli, "test", entry, "--track-memory", "--ownership-audit",
                     "--generated", work / "tests.odin")
        output = result.stdout + result.stderr
        if "Memory tracking is enabled" not in output or f"Finished {count} tests" not in output:
            raise RuntimeError(output[-1200:])
        print(f"{entry} passed {count} tracked tests.", flush=True)

    print(work.name, flush=True)
    if candidate:
        run("git", "apply", HERE / "checked.patch")
    cli = work / "kvist"
    run("odin", "build", "src/cli/kvist", "-warnings-as-errors", "-thread-count:2", f"-out:{cli}")
    for checked in ([False, True] if candidate else [False]):
        suite = "checked" if checked else "native"
        for file in ("main.kvist", "width/main.kvist"):
            source = (HERE / file).read_text()
            target = work / suite / file
            target.parent.mkdir(exist_ok=True)
            target.write_text(opt_in(source) if checked else source)
        tracked(f"{suite}/main.kvist", 12)
        width = run(HERE.parent / "verify-width.sh", cli, work / suite / "width/main.kvist")
        print(f"{suite} widths: {width.stdout.splitlines()}", flush=True)
    if candidate:
        shutil.copytree(HERE / "mixed", work / "mixed")
        tracked("mixed/main.kvist", 4)
        check_options(work, cli, run)
        check_cache(work, cli, run)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="kvist-checked-") as temp:
        for name, candidate in (("standard", False), ("candidate", True)):
            compare(Path(temp).resolve() / name, candidate)
