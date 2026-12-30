"""Recover a writable Vev session alongside a bounded journal reduction."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
VEV = "42f40548d6db36fd2272478993c494bfe6d60e6a"
BUFFERED = "9c697dbe558ce9b72ed685eedb510f8a4fe32419"
TRANSFORMED = "5954b49630d399eb539eef09267d9d9368474bda"
SESSIONS = Path("experiments/functional/durable/session-tests")

# Use the same tracked builds and ownership warning policy as the open-view probe.
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check


def check_ids(work, env, cli):
    root = Path("experiments/functional")
    tasks = root / "tasks"
    suite = tasks / "main.kvist"
    check(work, env, cli, suite, "original-tasks", 13)
    views = work / root / "vev/views.kvist"
    source = views.read_text()
    start = source.index("  (let [cursor xs acc init]", source.index("(defn- reduce-ids "))
    end = source.index("\n\n(defn- reduce-matches ", start)
    views.write_text(source[:start] + """  (let [cursor xs]
    (coll.reduce-cursor step init next-id (addr cursor))))""" + source[end:])
    shutil.copyfile(HERE / "tasks.kvist", work / tasks / "ranking.kvist")
    output, _ = check(work, env, cli, suite, "cursor-tasks", 15)
    if "reduce_cursor" not in output.read_text() and not any(
            "reduce_cursor" in path.read_text() for path in work.glob("cursor-tasks.odin.packages/**/*.odin")):
        raise AssertionError("no shared cursor reduction in generated tasks")
    check(work, env, cli, root / "sets/tests/main.kvist", "cursor-sets", 3)


def check_batches(work, env, cli):
    suite = SESSIONS / "main.kvist"
    check(work, env, cli, suite, "buffered", 25)
    shutil.copyfile(HERE / "batches.kvist", work / SESSIONS / "batches.kvist")
    check(work, env, cli, suite, "batches", 28)


def check_transformed(work, env, cli):
    suite = SESSIONS / "main.kvist"
    check(work, env, cli, suite, "actors", 28)
    shutil.copyfile(HERE / "transformed.kvist", work / SESSIONS / "transformed.kvist")
    check(work, env, cli, suite, "transformed", 29)


def unpack(work, env, vev, revision):
    archive = subprocess.check_output(["git", "-C", vev.resolve(), "archive", revision,
                                       "experiments/functional"], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
    print(f"Vev {revision}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-journal-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "KVIST_NO_COMPILE_CACHE"):
            env.pop(key, None)
        unpack(work, env, args.vev, VEV)
        cli = args.compiler.resolve()
        suite = SESSIONS / "main.kvist"
        check(work, env, cli, suite, "original", 17)
        for name in ("journal.kvist", "checks.kvist"):
            shutil.copyfile(HERE / name, work / SESSIONS / name)
        output, _ = check(work, env, cli, suite, "journal", 22)
        source = output.read_text()
        opener = source.split("open_editors :: proc(", 1)[1].split("\n}", 1)[0]
        if (source.count("coll__reduce_cursor(step, init, next_revision_bang, source.replay)") != 1
                or opener.count("backend.load(") != 1 or opener.count("reduce_revisions(") != 1
                or opener.count("__resume(") != 1 or re.search(r"\[dynamic\]\S*__Stamp\b", opener)):
            raise AssertionError("expected one load, cursor reduction into IDs and a tail resume")
        check_ids(work, env, cli)

        for revision, probe in ((BUFFERED, check_batches), (TRANSFORMED, check_transformed)):
            snapshot = work / revision[:8]
            snapshot.mkdir()
            env["PWD"] = str(snapshot)
            unpack(snapshot, env, args.vev, revision)
            probe(snapshot, env, cli)


if __name__ == "__main__":
    main()
