"""Trace tuple buffers, superseded rows and borrowed input containers."""

import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
VEV = "2dce405cecddb41ad7b87f5dd9276ca31c97fc1e"

# The tracker names the allocation site, even when a later append grows items.
OLD_ITEMS = {
    "one_variable": ["clone_binding"],
    "two_variables": ["clone_binding", "binding_store_bang"],
    "conflicting_variable": ["clone_binding"],
}
FLAT_BUFFERS = {"empty_tuple": 1, "one_variable": 1, "two_variables": 1}

NESTED_ITEMS = {
    "nested_tuple": ["clone_binding"] * 2 + ["binding_store_bang"],
    "tuple_with_collection": ["clone_binding"] + ["binding_store_bang"] * 2,
    "empty_collection_in_tuple": ["clone_binding"],
    "collection_with_conflict": ["clone_binding", "binding_store_bang"] * 3,
}
NESTED_BUFFERS = {"nested_tuple": 2, "tuple_with_collection": 1, "collection_with_conflict": 2}
SET_CONTAINERS = {
    "collection_of_set": ["value_set"],
    "nested_set_containers": ["value_set", "value_vector"],
}


def run(work, compiler, label, expected, count):
    cmd = [compiler, "test", "main.kvist", "--ownership-audit", "--track-memory",
           "--generated", work / "generated.odin"]
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    result = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True, timeout=300)
    log = result.stdout + result.stderr
    status = f"{len(expected)} tests failed." if expected else "All tests were successful."
    report, marker, summary = log.partition(f"Finished {count} tests in ")
    if (result.returncode != int(bool(expected)) or not marker
            or status not in summary or "Memory tracking is enabled" not in log
            or "+++ bad free" in log or "[WARN " in log):
        raise RuntimeError(f"{label}\n{log[-4000:]}")

    # The text after 'Finished' repeats failures in a summary.
    sites = {}
    test = None
    for line in report.splitlines():
        failure = re.search(r"Memory failure in `tests\.(\w+)` with (\d+) leaks? and 0 bad frees", line)
        if failure:
            test, total = failure.groups()
            if test in sites or test not in expected or int(total) != len(expected[test]):
                raise RuntimeError(f"{label}: unexpected failure: {line}")
            sites[test] = Counter()
        elif "+++ leak" in line:
            site = re.search(r":v__(\w+)\(\)\]", line)
            if not test or not site:
                raise RuntimeError(f"{label}: unknown allocation site: {line}")
            sites[test][site[1]] += 1
        elif "[ERROR]" in line and ":: tests." not in line:
            raise RuntimeError(f"{label}: {line}")
    if sites != {name: Counter(origins) for name, origins in expected.items()}:
        raise RuntimeError(f"{label}: unexpected allocation sites: {sites}")

    warnings = Counter(line for line in log.splitlines() if "warning[KVO" in line)
    if any("main.kvist:" in line for line in warnings):
        raise RuntimeError(f"{label}: unexpected warning in test fixture")
    print(f"{label}: {sum(map(len, expected.values()))} leaks, no bad frees, {sum(warnings.values())} warnings", flush=True)
    return warnings


def storage_rows(work, compiler, path):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    text = subprocess.check_output([compiler, "lifetimes", path, "--locals", "--directory"],
                                   cwd=work, env=env, text=True, timeout=300)
    for line in text.splitlines()[1:]:
        _, site, _, proc, local, binding, _, kind, detail = line.split("\t")
        if kind in ("element-storage", "diagnostic"):
            yield proc, local, binding, site, detail.split(" [", 1)[0]


def inspect_owned(work, compiler):
    path = work / "src/vev/db_read_source_binding.kvist"
    actual = Counter((site, detail) for proc, local, _, site, detail in storage_rows(work, compiler, path)
                     if proc == "db-read-source-bind-input-pattern-owned"
                     and (local, site) in {("current", "37"), ("owned-value", "29")})
    arms = " in .Vector, .Map, .Set arms, fallback returns input"
    expected = Counter({
        ("37", "current[].items rebuilt by db-read-source-clone-binding-owned from binding.items"): 1,
        ("37", "current[].items[].value.items rebuilt by value-owned from binding.items[].value.items" + arms): 1,
        ("29", "owned-value.items rebuilt by value-owned from value.items" + arms): 1,
    })
    if actual != expected:
        raise RuntimeError(f"unexpected owned payloads: {actual}, expected {expected}")
    print("Verified the separate storage of vector, map and set containers and the fallback.")


def inspect_tuple(work, compiler, path, *, fixed):
    actual = Counter((site, detail) for proc, local, binding, site, detail in storage_rows(work, compiler, path)
                     if (proc, local, binding) == ("bind-input-pattern", "current", "268"))
    outer = "delete of current does not release current[].items"
    expected = Counter({
        ("269", "current[].items rebuilt by clone-binding from binding.items"): 1,
        ("269", "current[].items[].value.items shares storage with binding.items[].value.items"): 1,
        ("279", "out[].items shares storage with current[].items"): 1,
    })
    if fixed:
        expected["276", "delete-bindings-shallow deletes current[].items before current"] += 1
        expected["276", "delete of current[].items does not release current[].items[].value.items"] += 1
        expected["279", outer] += 1
    else:
        expected["268", "KVO002 unreleased local"] += 1
        expected["276", outer] += 1
    if actual != expected:
        raise RuntimeError(f"unexpected tuple operations: {actual}, expected {expected}")
    print("Verified the original and corrected storage paths." if fixed else "Verified the original storage paths.")


def verify(work, compiler, repo, nested, inspect):
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV, "src/vev"],
                                      env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, check=True)
    fixture = HERE / "nested" if nested else HERE
    (work / "main.kvist").write_bytes((fixture / "main.kvist").read_bytes())
    count = 7 if nested else 5
    containers = SET_CONTAINERS if nested else {}
    items = {**NESTED_ITEMS, **containers} if nested else OLD_ITEMS
    original = {test: sites.copy() for test, sites in items.items()}
    buffers = NESTED_BUFFERS if nested else FLAT_BUFFERS
    for name, n in buffers.items():
        original.setdefault(name, []).extend(["bind_input_pattern"] * n)
    path = work / "src/vev/query_input.kvist"
    source = path.read_text()
    if inspect:
        inspect_tuple(work, compiler, path, fixed=False)
        inspect_owned(work, compiler)
    before = run(work, compiler, "Original", original, count)

    # Preserve source line numbers so all unrelated diagnostics must match exactly.
    rows = source.splitlines(keepends=True)
    if rows[278].strip() != "(arr.push! out candidate))))" or rows[275].strip() != "(delete current)":
        raise ValueError("tuple loop changed")
    rows[278] = rows[278].replace("))))", ")) (delete current)))")
    path.write_text("".join(rows))
    outer = run(work, compiler, "Release final current", items, count)
    removed = list((before - outer).elements())
    if (outer - before or len(removed) != 1 or
            "query_input.kvist:268:22: warning[KVO002/unreleased-owned-local]: owned local current " not in removed[0]):
        raise RuntimeError(f"unexpected warning change: {removed}, {outer - before}")

    rows[275] = rows[275].replace("(delete current)", "(delete-bindings-shallow current)")
    path.write_text("".join(rows))
    if inspect:
        inspect_tuple(work, compiler, path, fixed=True)
    both = run(work, compiler, "Also release superseded candidate items", containers, count)
    if both != outer:
        raise RuntimeError(f"unexpected warning change: {outer - both}, {both - outer}")
    if nested:
        # Give sets the same recursive container cleanup as maps. Keep line
        # numbers stable so the comparison includes every upstream warning.
        lifecycle = work / "src/vev/runtime_lifecycle.kvist"
        lines = lifecycle.read_text().splitlines(keepends=True)
        if not lines[232].startswith("(defn delete-value-containers-shallow ") or lines[244].strip() != "(do)))":
            raise ValueError("value cleanup changed")
        lines[244] = "    .Set (do (for [item value.items] (delete-value-containers-shallow item)) (delete value.items)) (do)))\n"
        lifecycle.write_text("".join(lines))
        sets = run(work, compiler, "Also release set containers", {}, count)
        if sets != both:
            raise RuntimeError(f"unexpected warning change: {both - sets}, {sets - both}")
    passed = "seven" if nested else "five"
    print(f"Only KVO002 at query_input.kvist:268:22 disappeared. All {passed} corrected cases passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--nested", action="store_true",
                        help="probe nested patterns, set containers and the owned-copy control")
    parser.add_argument("--inspect", action="store_true", help="check element storage before and after the edits")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-binding-") as directory:
        verify(Path(directory).resolve(), args.compiler.resolve(), args.vev.resolve(), args.nested, args.inspect)
