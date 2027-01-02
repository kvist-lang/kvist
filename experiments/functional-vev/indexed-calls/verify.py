"""Check what Kvist knows about Vev calls that Odin still dispatches."""

import argparse
import csv
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from recovery.verify import check


VEV = "8937648b5424493389bda934a39adeb4264e4db1"
TRIALS = Path("experiments/functional/api-trials")
API = Path("kvist/api")


def combine(work):
    named = work / API / "named"
    read = named / "read.kvist"
    selection = named / "selection.kvist"
    read.write_text(read.read_text().replace("(defn referrers ", "(defn- from-entity "))
    selection.write_text(selection.read_text().replace("(defn referrers-many ", "(defn- from-rows ")
                         + "\n(def referrers (overload from-entity from-rows))\n")
    for file in (work / TRIALS).rglob("*.kvist"):
        source = file.read_text()
        if "v.referrers-many" in source:
            file.write_text(source.replace("v.referrers-many", "v.referrers"))


def inspect(work, env, compiler, path):
    output = subprocess.check_output([compiler, "lifetimes", path, "--calls"], cwd=work,
                                     env=env, text=True, timeout=180)
    rows = list(csv.DictReader(output.splitlines(), delimiter="\t"))
    source = (work / path).read_text().splitlines()

    def expect(line, call, kind, declaration, target, symbol, detail):
        column = source[line - 1].index("(" + call + " ") + 2
        site = [r for r in rows if r["file"] == str(path) and r["line"] == str(line)
                and r["column"] == str(column) and r["call"] == call]
        matches = [r for r in site if r["kind"] == kind]
        if len(matches) != 1:
            raise AssertionError(f"{path}:{line} expected one {kind} for {call}, got {site}")
        row = matches[0]
        actual = row["declaration"], Path(row["target_file"]), row["symbol"], row["detail"]
        expected = declaration, work / API / target, symbol, detail
        if actual != expected:
            raise AssertionError(f"{path}:{line} expected {expected}, got {actual}")
        text = (work / API / target).read_text().splitlines()[int(row["target_line"]) - 1]
        if not text[int(row["target_column"]) - 1:].startswith(declaration + " "):
            raise AssertionError(f"Wrong declaration location for {declaration} in {target}")

    def overload(line, call, group, member, result):
        group_file = "named/read.kvist" if group == "read" else "named/selection.kvist"
        member_file = "named/selection.kvist" if member == "from-rows" else "named/read.kvist"
        symbol = "v__" + group
        expect(line, call, "group", group, group_file, symbol, "resolved by Odin")
        expect(line, call, "signature", member, member_file, symbol, f"results ({result}, v__Read_Error)")

    if path.parent.name == "network":
        overload(212, "v.get", "read", "find-id", "raw__Entity")
        overload(213, "v.referrers", "referrers", "from-entity", "v__q__Entities")
        expect(222, "count", "implementation", "size", "query/read.kvist", "v__q__size", "Counted")
    else:
        overload(165, "v.referrers", "referrers", "from-entity", "v__q__Entities")
        overload(166, "v.referrers", "referrers", "from-rows", "v__Incoming")
        expect(173, "into", "implementation", "expand", "named/selection.kvist", "v__expand", "Reducible")
    print(f"{path.parent.name} groups, signatures and protocol implementations verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=HERE.parents[2] / "src/kvist")
    args = parser.parse_args()
    compiler = args.compiler.resolve()
    with tempfile.TemporaryDirectory(prefix="kvist-indexed-") as tmp:
        work = Path(tmp).resolve()
        env = dict(os.environ, GIT_NO_LAZY_FETCH="1", KVIST_ROOT=str(args.library.resolve()),
                   KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work), PWD=str(work))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        archive = subprocess.check_output(["git", "-C", args.vev.resolve(), "archive", VEV,
                                           "kvist", TRIALS], env=env)
        subprocess.run(["tar", "-xf", "-"], cwd=work, input=archive, check=True)
        print(f"Vev {VEV}")
        combine(work)
        suites = {"network": 10, "collections": 9}
        for suite, tests in suites.items():
            check(work, env, compiler, TRIALS / suite / "main.kvist", suite, tests)
        for suite in suites:
            inspect(work, env, compiler, TRIALS / suite / "main.kvist")


if __name__ == "__main__":
    main()
