"""Compare explicit readers with overloaded attributes in an archived Vev checkout."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
PINS = {
    "transfers": ("2eccc472c97ed956fe926b8d7f778b0933c23bcb", 30),
    "attributes": ("9cbef5a4cd9154b2795484288c4f143c432c0595", 19),
    "navigation": ("8fe427a7475aa44496259dcc8a739d45a11eb1a5", 23),
}
READERS = {"b.payment-days": "b.read-payment-days", "a.company": "a.read-company"}
KNOWN = "durable/pages/read.kvist:52:43: warning[KVO008/automatic-cleanup-not-proven, conservative]"


def replace_keep(path, readers):
    source = path.read_text()
    for before, after in readers.items():
        if f"(keep {before})" not in source:
            raise ValueError(f"Missing {before} in {path}")
        source = source.replace(f"(keep {before})", f"(keep {after})")
    path.write_text(source)


def run(app, work, compiler, library, label, count, saved):
    generated = work / "client.odin"
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache"),
               TMPDIR=str(work), PWD=str(app))
    for mode, command in (
        ("debug", [compiler, "test", "tests/main.kvist", "--track-memory", "--ownership-audit",
                   "--generated", generated]),
        ("speed", ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                   "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'speed'}"]),
    ):
        result = subprocess.run(command, cwd=app, env=env, capture_output=True, text=True, timeout=300)
        log = result.stdout + result.stderr
        warnings = [line for line in log.splitlines() if "warning[" in line]
        if (result.returncode or f"Finished {count} tests in " not in log
                or "All tests were successful" not in log or "Memory tracking is enabled" not in log
                or any(x in log for x in ("+++ leak", "+++ bad free", "[WARN "))
                or (warnings and (mode != "debug" or len(warnings) != 1 or KNOWN not in warnings[0]))):
            raise RuntimeError(f"{label} {mode} failed\n{log[:4000]}")
        print(f"{label} {mode}: {count} tracked tests, {len(warnings)} known page warning(s)")
    code = generated.read_text()
    for reader, calls in (("payment_days", 5 + saved), ("company", 2 + saved)):
        if code.count(f"__read_{reader}(kvist_item)") != calls:
            raise RuntimeError(f"Expected {calls} direct calls to read_{reader}")
    return code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    parser.add_argument("--constructors", type=Path, help="optional alternate compiler directory for the match comparison")
    parser.add_argument("--snapshot", choices=PINS, default="transfers")
    args = parser.parse_args()
    revision, original = PINS[args.snapshot]
    cli, library = args.compiler.resolve(), args.library.resolve()
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1")
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    with tempfile.TemporaryDirectory(prefix="attrs-") as tmp:
        work = Path(tmp).resolve()
        archive = subprocess.check_output(
            ["git", "-C", args.vev.resolve(), "archive", revision, "experiments/functional", "examples/invoicing"],
            env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        app = work / "examples/invoicing"
        summary, catalog = app / "tests/summary.kvist", app / "tests/catalog.kvist"
        shutil.copy(HERE / summary.name, summary)
        fields = work / "experiments/functional/fields/fields.kvist"
        saved = args.snapshot == "transfers"
        original_catalog, original_fields = catalog.read_text(), fields.read_text()
        if saved:
            # Vev adopted public attributes. Reconstruct its earlier explicit
            # spellings only for the baseline in this temporary archive.
            replace_keep(catalog, READERS)
            fields.write_text(original_fields.replace("(defn- ~read ", "(defn ~read "))
        replace_keep(summary, READERS)
        print(f"Vev {revision}")
        reference = run(app, work, cli, library, "explicit", original + 1, saved)

        fields.write_text(fields.read_text().replace("(defn ~read ", "(defn- ~read "))
        result = subprocess.run([cli, "compile", "tests/main.kvist", "-o", work / "private.odin"],
                                cwd=app, env=dict(env, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache")),
                                capture_output=True, text=True, timeout=120)
        if not result.returncode or "source package member is private or undefined" not in result.stderr:
            raise RuntimeError(f"Direct access to a private reader should fail\n{result.stderr[:1000]}")
        for path in (summary, catalog):
            replace_keep(path, {value: name for name, value in READERS.items()})
        if saved and (catalog.read_text() != original_catalog or fields.read_text() != original_fields):
            raise RuntimeError("The selected client must use the original Vev catalog and fields")
        selected = run(app, work, cli, library, "overload", original + 1, saved)
        if reference != selected:
            raise RuntimeError("Changing the reader selections changed generated client code")
        print(f"Identical generated client, {7 + 2 * saved} direct calls, private readers inaccessible")
        shutil.copy(HERE / "decisions.kvist", app / "tests")
        if args.constructors:
            candidate = args.constructors.resolve()
            cli, library = candidate / "kvist", candidate / "src/kvist"
        run(app, work, cli, library, "constructors", original + 2, saved)


if __name__ == "__main__":
    main()
