"""Compare explicit and callback-inferred initial views in an archive of Vev."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "6a2e9e8ff78d37090058f80e81c90100240eb61e"
DURABLE = Path("experiments/functional/durable")


def change(work):
    session = work / DURABLE / "session/session.kvist"
    client = work / DURABLE / "session-tests/recovery.kvist"
    original = session.read_text()
    marker = "$release: (fn [view: ^A]) initial: A]"
    if original.count(marker) != 1:
        raise AssertionError("missing open-view signature")
    session.write_text(original.replace(marker, marker[:-1] + " :default (zero A)]")
                       + "\n" + (HERE / "recover.kvist").read_text())
    # Keep the two explicit nonempty prefixes and the invoice's account selector.
    source, omitted = re.subn(r"(visit! (?:release|discard)-log!) \(Log\)", r"\1", client.read_text())
    direct = "db.open-view (addr owner) path backend nil visit! release-log!)"
    if omitted != 8 or source.count(direct) != 3 or source.count("(prefix first)") != 2:
        raise AssertionError("unexpected recovery cases")
    client.write_text(source.replace(direct, direct.replace("db.open-view", "db.recover")))


def check(work, env, cli, path, label, expected=None):
    generated = work / f"{label}.odin"
    for mode, command in (
        ("debug", [cli, "test", path, "--generated", generated, "--track-memory", "--ownership-audit"]),
        ("speed", ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                   "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / label}"]),
    ):
        result = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=300)
        log = result.stdout + result.stderr
        warnings = [line for line in log.splitlines() if "warning[" in line]
        count = re.search(r"Finished (\d+) tests in .*All tests were successful", log)
        if (result.returncode or not count or "Memory tracking is enabled" not in log
                or (expected is not None and int(count[1]) != expected)
                or any(marker in log for marker in ("+++ leak", "+++ bad free", "[WARN "))
                or len(warnings) > 1 or any("durable/pages/read.kvist:52:43: warning[KVO008/" not in w for w in warnings)):
            raise RuntimeError((command, log[-2600:]))
        expected = int(count[1])
        print(f"{label} {mode}: {expected} tracked tests, {len(warnings)} known page warning(s)")
    return generated, expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-view-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "KVIST_NO_COMPILE_CACHE"):
            env.pop(key, None)
        archive = subprocess.check_output(["git", "-C", args.vev.resolve(), "archive", VEV,
                                           "experiments/functional", "examples/invoicing"], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        cli = args.compiler.resolve()
        sessions = DURABLE / "session-tests/main.kvist"
        invoices = "examples/invoicing/tests/main.kvist"
        check(work, env, cli, sessions, "original", 17)
        _, total = check(work, env, cli, invoices, "invoices")
        change(work)
        output, _ = check(work, env, cli, sessions, "inferred", 17)
        source = output.read_text()
        calls = [line for line in source.splitlines() if "db__open_view(" in line]
        if (sum("Log{}" in line for line in calls) != 5 or sum("prefix(first)" in line for line in calls) != 2
                or source.count("db__recover(") != 3):
            raise AssertionError("expected five inferred, two seeded and three forwarded calls")
        check(work, env, cli, invoices, "seeded", total)
        print("Five inferred views, three forwarded calls and two preserved prefixes")


if __name__ == "__main__":
    main()
