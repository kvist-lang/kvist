"""Compare the caller's two cleanup policies and an optional Vev archive."""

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


def invoke(work, compiler, command, baseline=False, leaks=False):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / ("old-cache" if baseline else "cache")))
    result = subprocess.run([compiler, *command, "--ownership-audit"], cwd=work, env=env,
                            capture_output=True, text=True, timeout=300)
    log = result.stdout + result.stderr
    if result.returncode != int(leaks) or "+++ bad free" in log or "[WARN " in log:
        raise RuntimeError(log[-3000:])
    if command[0] == "test":
        if "Finished 2 tests in " not in log or "Memory tracking is enabled" not in log:
            raise RuntimeError(log[-3000:])
        if leaks:
            for name in ("selected", "fallback"):
                if f"Memory failure in `tests.{name}` with 2 leaks and 0 bad frees" not in log:
                    raise RuntimeError(log[-3000:])
        if log.count("+++ leak") != (4 if leaks else 0):
            raise RuntimeError(log[-3000:])
    if command[0] == "compile" and not baseline:
        check_guards(log)
    return Counter(line for line in log.splitlines() if "warning[KVO" in line)


def check_guards(log):
    # The caller and the actual cleanup conditions live in different files.
    expected = {}
    for child in ("datoms", *("indexes." + i for i in
                              ("current", "current_avet", "eavt", "aevt", "avet", "vaet"))):
        for leaf in ("chunks", "chunk_starts", "refs"):
            expected[f"snapshot.{child}.{leaf}"] = (
                ("824", "delete-shared-datom-log", "log") if child == "datoms"
                else ("88", "delete-shared-int-index", "index"))
    hits = re.findall(
        r"index_storage\.kvist:2824:34: warning\[KVO008/[^\]]+, conservative\]: "
        r"explicit cleanup of aggregate field `([^`]+)`[^\n]*\n[^\n]*\n[^\n]*\n"
        r"[^\n]*shared_index_log\.kvist:(\d+):9: note: one cleanup path in (\S+) "
        r"requires this condition to be true\n +\(when \(= (\w+)\.refs\[0\] 0\)", log)
    if len(hits) != len(expected) or {field: (line, proc, param) for field, line, proc, param in hits} != expected:
        raise RuntimeError(f"unexpected reference-count guards: {hits}")
    print("Traced 21 snapshot fields to both reference-count conditions.")


def account_for_confidence(before, after):
    # Since 7a14237a, a conditional destroy keeps a possible live path for
    # value diagnostics. Require the exact edits and no message changes.
    expected = {
        **{f"query_dispatch.kvist:{i}:15": f"empty.{name}" for i, name in
           enumerate(("current", "current_avet", "eavt", "aevt", "avet", "vaet"), 445)},
        **{f"query_source_stream.kvist:{line}:{col}": "out_stream.run_page" for line, col in
           ((1316, 17), (1318, 45), (1412, 17), (1414, 45))},
        "shared_index_log.kvist:210:5": "out.chunks",
        "shared_index_log.kvist:580:5": "out.chunks",
    }
    for site, field in expected.items():
        suffix = (f"{site}: warning[KVO003/use-after-ownership-transfer]: "
                  f"owned local {field} is used after ownership transfer")
        [old] = [line for line in before if line.endswith(suffix)]
        new = old.replace("transfer]:", "transfer, conservative]:")
        if before[old] != 1 or after[new] != 1:
            raise RuntimeError(f"expected one confidence change at {site}")
        before[old] -= 1
        before[new] += 1
    print("Verified 12 KVO003 confidence changes after conditional cleanup.")


def reduced(work, compiler, baseline=False):
    source = (HERE / "main.kvist").read_text()
    defer = "    (defer (delete-query branch-query))\n"
    if source.count(defer) != 1:
        raise RuntimeError("expected one explicit cleanup")
    for mode, code in (("explicit", source), ("automatic", source.replace(defer, ""))):
        (work / "main.kvist").write_text(code)
        generated = work.parent / "generated.odin"
        leaks = baseline and mode == "automatic"
        warnings = invoke(work, compiler, ["test", "main.kvist", "--track-memory",
                                           "--generated", generated], baseline, leaks)
        fields = ("tracks", "years")
        if sum(warnings.values()) != (2 if baseline else 0):
            raise RuntimeError(warnings)
        body = generated.read_text().split("answer :: proc", 1)[1].split("\n}", 1)[0]
        if body.count("defer delete_query(branch_query)") != int(mode == "explicit"):
            raise RuntimeError(body)
        for field in fields:
            if baseline and not any("warning[KVO008/" in w and f"`branch_query.{field}`" in w
                                    for w in warnings):
                raise RuntimeError(warnings)
            if body.count(f"defer delete(branch_query.{field})") != int(mode == "automatic" and not baseline):
                raise RuntimeError(body)
        print(f"{'baseline' if baseline else 'candidate'} {mode} with both exits: "
              f"{sum(warnings.values())} warnings, {4 if leaks else 0} leaks")


def pinned(work, compiler, baseline, repo):
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV, "src/vev"],
                                      env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, check=True)
    (work / "main.kvist").write_text("""(package main)
(import v "./src/vev")
(defn main [] (let [rel (v.query-relation-empty)] (v.delete-query-relation rel)))
""")
    generated = work.parent / "vev.odin"
    command = ["compile", "main.kvist", "-o", generated]
    if baseline:
        before = invoke(work, baseline, command, baseline=True)
        original = generated.read_bytes()
    after = invoke(work, compiler, command)
    if any("`branch_query." in line for line in after):
        raise RuntimeError("a query descriptor is still treated as consumed")
    print(f"Vev {VEV[:8]} direct import: {sum(after.values())} warnings")
    if not baseline:
        return
    if generated.read_bytes() != original:
        raise RuntimeError("the emitted Vev code changed")
    fields = """aggregates clauses collection_inputs find function_clauses get_elses get_somes
                grounds input_specs inputs not_groups or_groups predicates pulls relation_inputs
                return_map_keys rule_call_plans rule_calls rules tuple_inputs where_steps with"""
    expected = Counter((line, field) for line in ("686", "870") for field in fields.split())
    account_for_confidence(before, after)
    removed = Counter()
    for line in (before - after).elements():
        hit = re.search(r"db_read_source_query\.kvist:(\d+):\d+: warning\[KVO008/[^]]+\]: "
                        r"explicit cleanup of aggregate field `branch_query\.(\w+)`", line)
        if not hit:
            raise RuntimeError(line)
        removed[hit.groups()] += 1
    if after - before or removed != expected:
        raise RuntimeError(f"unexpected changes: {after - before}, {removed}")
    print("Only 22 KVO008 per call disappeared. Generated Vev Odin is identical.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve(), required=True)
    parser.add_argument("--baseline", type=lambda path: Path(path).resolve(),
                        help="compiler at b51c71b3, expected to leak in the automatic case")
    parser.add_argument("--vev", type=Path, help="local Vev repository with the pinned revision")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-relation-") as directory:
        root = Path(directory)
        (root / "reduced").mkdir()
        if args.baseline:
            reduced(root / "reduced", args.baseline, baseline=True)
        reduced(root / "reduced", args.compiler)
        if args.vev:
            (root / "app").mkdir()
            pinned(root / "app", args.compiler, args.baseline, args.vev.resolve())
