"""Compare borrowed live reports with owned listener copies and a second owner."""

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


def run(work, compiler, *, compile_only=False, tests=1, reset_leak=False):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    cmd = (["compile", "main.kvist", "-o", work.parent / "negative.odin"] if compile_only
           else ["test", "main.kvist", "--track-memory"])
    p = subprocess.run([compiler, *cmd, "--ownership-audit"], cwd=work, env=env,
                       capture_output=True, text=True, timeout=240)
    log = p.stdout + p.stderr
    summary = f"Finished {tests} test" + ("s" if tests != 1 else "") + " in "
    if not compile_only and (summary not in log or "Memory tracking is enabled" not in log):
        raise RuntimeError(log[-3200:])
    if reset_leak:
        if (p.returncode != 1 or "1 test failed" not in log
                or "Memory failure in `tests.reset_populated` with 9 leaks and 0 bad frees" not in log
                or log.count("+++ leak") != 9):
            raise RuntimeError(log[-3200:])
    elif p.returncode or "+++ leak" in log or "+++ bad free" in log or "[WARN " in log:
        raise RuntimeError(log[-3200:])
    return Counter(line for line in log.splitlines() if "warning[KVO" in line)


def edit(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"expected a single occurrence of {old!r}")
    return source.replace(old, new)


def reduced(work, compiler):
    source = (HERE / "main.kvist").read_text()
    original = edit(source, ":after conn^.db)))", ":after after)))")
    original = edit(original, "(from-apply before conn^.db)", "(from-apply before after)")
    original = edit(original, """after (fresh n)]
    (set! conn^.db after)
    (let [report (Report :ok true :before before :after conn^.db)]
      report)))""", """after (fresh n)
        report (Report :ok true :before before :after after)]
    (set! conn^.db after)
    report))""")
    unsafe = edit(original, ":after after)))", ":after after :owns-after true)))")
    for name, code, expected in (("original", original, 3), ("owner first", source, 0),
                                 ("second owner", unsafe, 3)):
        (work / "main.kvist").write_text(code)
        warnings = run(work, compiler, compile_only=code == unsafe)
        moved = [line for line in warnings.elements() if "warning[KVO003/" in line]
        if len(moved) != expected or any("owned local after.rows " not in line for line in moved):
            raise RuntimeError(f"{name}: {warnings}")
        if any("warning[KVO008/" not in line and line not in moved for line in warnings):
            raise RuntimeError(f"{name}: {warnings}")
        check = "compile only" if code == unsafe else "passed memory tracking"
        print(f"{name}: {len(moved)} KVO003, {check}", flush=True)


def owner_first(source):
    # Keep the same line count so diagnostics elsewhere compare exactly.
    rows = source.splitlines(keepends=True)
    rows[177] = edit(rows[177], ":db-after after", ":db-after conn^.db")
    rows[830] = edit(rows[830], "before after applied", "before conn^.db applied")
    rows[972] = edit(rows[972], "(build-db out)))", "(build-db out)))]")
    rows[973] = edit(rows[973], "report (Tx-Report", "(let [report (Tx-Report")
    rows[976] = edit(rows[976], ":db-after after", ":db-after conn^.db")
    rows[989] = edit(rows[989], "report))))", "report)))))")
    # Move the reset of out and the store to conn before report construction.
    return "".join(rows[:973] + rows[985:987] + rows[973:985] + rows[987:])


def stage_vev(work, repo):
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV, "src/vev"],
                                      env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, check=True)


def payload(work, compiler):
    (work / "main.kvist").write_bytes((HERE / "payload/main.kvist").read_bytes())
    warnings = run(work, compiler, tests=2)
    local = [line for line in warnings if "main.kvist:" in line]
    if local:
        raise RuntimeError("\n".join(local))
    print(f"Vev {VEV[:8]}: shared and independent reset payloads passed memory tracking")


def pinned(work, compiler):
    (work / "main.kvist").write_bytes((HERE / "pinned/main.kvist").read_bytes())
    path = work / "src/vev/transaction_validate.kvist"
    source = path.read_text()
    original = run(work, compiler, tests=2, reset_leak=True)
    after = Counter()
    expected_removed = Counter()
    for line in original.elements():
        hit = re.search(r"transaction_validate\.kvist:(\d+):\d+: warning\[KVO003/[^]]+\]: owned local after\.(\w+)", line)
        if hit:
            after[hit.groups()] += 1
            expected_removed[line] += 1
    fields = """current current_avet eavt eavt_entities eavt_entity_starts aevt avet vaet
                schema_value_types schema_cardinality_many schema_unique schema_ref schema_tuple_widths"""
    expected = Counter((site, field) for site in ("178", "831", "987") for field in fields.split())
    expected["178", "datoms"] += 1
    if after != expected:
        raise RuntimeError(f"unexpected after fields: {after}")
    print(f"Vev {VEV[:8]}: 14 + 13 + 13 KVO003, reset leaked 9 allocations", flush=True)
    variant = owner_first(source)
    path.write_text(variant)
    borrowed = run(work, compiler, tests=2, reset_leak=True)
    removed = original - borrowed
    if borrowed - original or removed != expected_removed:
        raise RuntimeError(f"unexpected changes: {removed}, {borrowed - original}")
    print("Owner first: only the 40 KVO003 disappeared, reset still leaked 9 allocations", flush=True)
    path.write_text(edit(variant, "before (clone-db conn^.db)", "before conn^.db"))
    if run(work, compiler, tests=2) != borrowed:
        raise RuntimeError("changing the previous owner also changed warnings")
    print("Transfer previous DB on reset: same warnings, both tests passed memory tracking")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve(), required=True)
    parser.add_argument("--vev", type=Path, help="also compare three variants of the pinned source")
    parser.add_argument("--payload-only", action="store_true",
                        help="only test resets to unrelated data against the original Vev source")
    args = parser.parse_args()
    if args.payload_only and not args.vev:
        parser.error("--payload-only requires --vev")
    with tempfile.TemporaryDirectory(prefix="kvist-snapshot-") as directory:
        work = Path(directory).resolve()
        if not args.payload_only:
            (work / "reduced").mkdir()
            reduced(work / "reduced", args.compiler)
        if args.vev:
            (work / "pinned").mkdir()
            stage_vev(work / "pinned", args.vev.resolve())
            if args.payload_only:
                payload(work / "pinned", args.compiler)
            else:
                pinned(work / "pinned", args.compiler)
