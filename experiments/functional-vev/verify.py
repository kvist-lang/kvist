"""Exercise two immutable Vev application snapshots against Kvist builds."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
PREVIOUS = "3ce877cd4a54281b63ac15b6d3dc07723e037902"
COLL_GATE = "vev/views.kvist:3:1: kvist:coll requires a compiler built with -define:KVIST_EXPERIMENTAL_EXTENSIONS=true"
ENTITY_GATE = "entities/view/view.kvist:7:28: standard Kvist requires a fixed scalar method result"
VEV = "e4309951ab933d2ad89014e25d299a097f86ef8b"
VIEWS = "9cf195b9376faa66fdda3cee704512757647b6e2"
SUITES = {VEV: ("tests", "sets/tests", "lookup"), VIEWS: ("entities",)}

# Table in the order used by the pinned functional/check.sh. The first
# snapshot has the same test counts for the three shared entry points.
COUNTS = {
    "tests": 10,
    "persistent": 9,
    "plans": 3,
    "traces": 3,
    "sets/tests": 3,
    "tasks": 13,
    "graph": 7,
    "hash/tests": 3,
    "lookup": 3,
    "schema": 4,
    "entities": 7,
    "locality": 3,
    "journal": 6,
    "durable": 4,
    "durable/past/tests": 3,
    "durable/snapshot/tests": 5,
    "durable/leaf/tests": 4,
    "durable/keys-test": 2,
    "durable/pages/tests": 7,
    "durable/refresh-tests": 7,
    "durable/overlay-tests": 10,
    "durable/restart-tests": 13,
    "durable/session-tests": 7,
    "durable/editor-tests": 11,
    "durable/projection-tests": 6,
    "tasks/impact-tests": 5,
    "reservations/tests": 10,
    "reservations/oracle": 1,
    "cardinality/tests": 3,
}

# Verify selected implementation calls in the generated caller, not declarations.
CALLS = {
    "tests": ("__fact_count(", "__reduce_facts(", "__reduce_entity(", "__read_quantity("),
    "sets/tests": ("__reduce_merge(",),
    "lookup": ("__fit(by_name,", "__read_quantity,"),
    "entities": ("__from_user(", "__from_account(", "__read_field("),
}
PAGE_READERS = {
    "entities", "durable/pages/tests", "durable/refresh-tests", "durable/overlay-tests",
    "durable/restart-tests", "durable/session-tests", "durable/editor-tests",
    "durable/projection-tests", "reservations/tests",
}


def full_suites(app):
    # Read the suite list as data without executing the upstream test script.
    match = re.search(r"^suites=\(([^)]*)\)", (app / "check.sh").read_text(), re.MULTILINE)
    if not match or match[1].split() != list(COUNTS):
        raise RuntimeError("Refresh the tracked test counts against functional/check.sh")
    return tuple(COUNTS)


def archive(repo, rev, subtree, dest):
    dest.mkdir()
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1")
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(key, None)
    data = subprocess.check_output(["git", "-C", repo, "archive", rev, subtree], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=dest, input=data, check=True)


def build(root, output, extensions=False):
    flags = ["-define:KVIST_EXPERIMENTAL_EXTENSIONS=true"] if extensions else []
    subprocess.run(["odin", "build", "src/cli/kvist", "-thread-count:2", "-warnings-as-errors",
                    f"-out:{output}", *flags], cwd=root, check=True)
    return output, root / "src/kvist"


def verify(work, app, suites, name, compiler, library, reject=None):
    print(f"{name} (compiler SHA-256 {hashlib.sha256(compiler.read_bytes()).hexdigest()})")
    lane = work / name
    lane.mkdir()
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(lane / "cache"),
               TMPDIR=str(lane), PWD=str(app))
    warning_count = 0
    for suite in suites:
        count = COUNTS[suite]
        generated = lane / (suite.replace("/", "-") + ".odin")
        result = subprocess.run([compiler, "test", f"{suite}/main.kvist", "--ownership-audit",
                                 "--track-memory", "--generated", generated],
                                env=env, cwd=app, timeout=300, text=True, capture_output=True)
        log = result.stdout + result.stderr
        if reject:
            if result.returncode != 1 or reject not in log or generated.exists():
                raise RuntimeError(f"{suite}: expected {reject}\n{log[:2000]}")
            print(f"  {suite}: expected rejection at {reject}")
            continue
        finished = f"Finished {count} tests in " if count != 1 else "Finished 1 test in "
        success = "All tests were successful" if count != 1 else "The test was successful"
        if (result.returncode or finished not in log or
                "Memory tracking is enabled" not in log or success not in log or
                any(mark in log for mark in ("+++ leak", "+++ bad free", "[WARN "))):
            raise RuntimeError(f"{suite}: expected {count} tracked tests\n{log[:3000]}")
        warnings = re.findall(r"^.*warning\[KVO.*", log, re.MULTILINE)
        if warnings and not (suite in PAGE_READERS and len(warnings) == 1 and
                            "durable/pages/read.kvist:52:43: warning[KVO008/" in warnings[0] and
                            ", conservative]" in warnings[0]):
            raise RuntimeError(f"{suite}: unexpected ownership warnings\n{warnings}")
        warning_count += len(warnings)
        source = generated.read_text()
        for call in CALLS.get(suite, ()):
            if call not in source:
                raise RuntimeError(f"{suite}: missing selected implementation {call}")
        unit = "test" if count == 1 else "tests"
        print(f"  {suite}: {count} tracked {unit} passed, {len(warnings)} ownership warning(s)")
    if not reject:
        total = sum(COUNTS[s] for s in suites)
        print(f"  {len(suites)} suites, {total} tracked tests passed, ownership warnings {warning_count}")


def single_query(root, original, candidate):
    """Try an ordinary Kvist library in a second copy after checking the original."""
    trial = root / "single-query"
    app = trial / "functional"
    shutil.copytree(original, app)
    model = app / "entities/model/model.kvist"
    source = model.read_text()
    start = source.index("  (let [e a.ref ids (v.ids")
    end = source.index("    (let [[person ok]", start)
    source = source[:start] + """  (let [e a.ref [id result] (coll.single (v.values e.db e.id owned-by))]
    (when (= result .Empty) (return (User) .Missing))
    (when (= result .Many) (return (User) .Ambiguous))
""" + source[end:]
    model.write_text(source.replace("(package model)", '(package model)\n(import coll "kvist:coll")', 1))
    verify(trial, app, ("entities",), "with-single", *candidate)
    packages = trial / "with-single/entities.odin.packages"
    for path in packages.glob("*/package.odin"):
        source = path.read_text()
        # Follow the actual call. The imported package prefix varies with the import graph.
        call = re.search(r"__owner :: proc\([^}]*id, result := (\w+__single__kvist_mapping_\d+)\(", source)
        if call and re.search(rf"{call[1]} :: proc\(xs: \w+\.v__Neighbors\)[^}}]*"
                              r"value := v__reduce_neighbors__kvist_capture_", source):
            print("  owner calls single specialized for Neighbors and uses its reducer")
            return
    raise RuntimeError("expected a concrete single query for Neighbors in the model package")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True, help="local Vev Git checkout")
    parser.add_argument("--compiler", type=Path, help="prebuilt candidate, otherwise build standard Kvist")
    parser.add_argument("--library", type=Path,
                        help="packages matching --compiler (default: this checkout's src/kvist)")
    parser.add_argument("--compare", action="store_true",
                        help="also build the old standard and both pinned extensions-only compilers")
    parser.add_argument("--single", action="store_true",
                        help="also test a generic single-item query in a separate copy of Vev")
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--full", action="store_true",
                       help="run all tracked debug suites from Vev 9cf195b9 on the candidate")
    scope.add_argument("--expect-entity-boundary", action="store_true",
                       help="require the known rejection of a record result on the entity suite only")
    args = parser.parse_args()
    if args.single and args.expect_entity_boundary:
        parser.error("--single needs a candidate that supports entity views")
    if args.library and not args.compiler:
        parser.error("--library needs --compiler")
    with tempfile.TemporaryDirectory(prefix="kvist-vev-functional-") as tmp:
        root = Path(tmp).resolve()
        library = args.library or ROOT / "src/kvist"
        candidate = ((args.compiler.resolve(), library.resolve()) if args.compiler
                     else build(ROOT, root / "candidate"))
        if args.compare:
            archive(ROOT, PREVIOUS, "src", root / PREVIOUS)
            standard = build(root / PREVIOUS, root / "standard")
            extensions = build(root / PREVIOUS, root / "extensions", True)
        for revision, suites in SUITES.items():
            if args.full and not args.compare and revision != VIEWS:
                continue
            work = root / revision[:8]
            archive(args.vev.resolve(), revision, "experiments/functional", work)
            app = work / "experiments/functional"
            pin = (app / "KVIST_REVISION").read_text().strip()
            print(f"Vev {revision} (Kvist pin {pin})")
            if args.compare:
                verify(work, app, suites, f"{PREVIOUS[:8]}-standard", *standard, reject=COLL_GATE)
                verify(work, app, suites, f"{PREVIOUS[:8]}-extensions", *extensions)
                if pin != PREVIOUS:
                    archive(ROOT, pin, "src", root / pin)
                    pinned = build(root / pin, root / "pinned", True)
                    verify(work, app, suites, f"{pin[:8]}-extensions", *pinned)
            if args.full and revision == VIEWS:
                suites = full_suites(app)
            reject = ENTITY_GATE if args.expect_entity_boundary and revision == VIEWS else None
            verify(work, app, suites, "candidate", *candidate, reject=reject)
            if args.single and revision == VIEWS:
                single_query(root, app, candidate)


if __name__ == "__main__":
    main()
