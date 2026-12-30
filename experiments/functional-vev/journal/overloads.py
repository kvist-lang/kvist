"""Compare Vev's separate history entry points with two public overload groups."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
VEV = "bb3e0f9b9603ce6df1630c5d3662b6f643430466"
sys.path.insert(0, str(HERE.parent))
from recovery.verify import DURABLE, check


def combine(work):
    journal = work / DURABLE / "session/journal.kvist"
    source = journal.read_text()
    for public, member in (("history-through", "read-history"), ("open-history", "reopen-history")):
        signature = f"(defn {public} ["
        if source.count(signature) != 1:
            raise AssertionError(f"missing journal wrapper for {public}")
        source = source.replace(signature, f"(defn- {member} [")
        source += f"(def {public} (overload {member} {public}-with))\n"
    journal.write_text(source)
    # Keep all Journal clients intact. Exercise the second overload member
    # by changing just the explicit backend calls in the session tests.
    for name in ("complete", "prefix"):
        client = work / DURABLE / f"session-tests/{name}.kvist"
        original = client.read_text()
        edited = original.replace("db.history-through-with ", "db.history-through ").replace(
            "db.open-history-with ", "db.open-history ")
        if edited == original:
            raise AssertionError(f"missing backend clients in {name}")
        client.write_text(edited)


def compare_sessions(original, overloaded):
    # A warm build has to use both new private wrappers and supply the
    # same arguments as the direct calls, including inferred Log seeds.
    if overloaded.count("db__read_history(") != 4 or overloaded.count("db__reopen_history(") != 2:
        raise AssertionError("journal calls did not select the new overload members")
    normalized = (overloaded.replace("overloaded-sessions.odin.packages/", "separate-sessions.odin.packages/")
                  .replace("db__read_history(", "db__history_through(")
                  .replace("db__reopen_history(", "db__open_history("))
    if normalized != original:
        raise AssertionError("session client code changed beyond the selected names and package paths")
    print("Session client Odin matches after normalizing two names and package paths")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-history-") as tmp:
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
        clients = {}
        for api in ("separate", "overloaded"):
            if api == "overloaded":
                combine(work)
            output, _ = check(work, env, cli, DURABLE / "session-tests/main.kvist", f"{api}-sessions", 39)
            clients[api] = output.read_text()
            check(work, env, cli, "examples/invoicing/tests/main.kvist", f"{api}-invoices", 44)
        compare_sessions(clients["separate"], clients["overloaded"])


if __name__ == "__main__":
    main()
