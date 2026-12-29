"""Check both exits of the Vev fallback with explicit and inferred cleanup."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]


def variants(source):
    yield "explicit", source
    automatic = source.replace("\n    (delete hit.items)\n    (delete miss.items)", "")
    inferred_miss = automatic.replace("\n    (delete row.items)", "")
    second = (automatic.replace("[row: Row hit?: bool]", "[hit?: bool row: Row]")
              .replace("(return (fresh 1) ok)", "(return ok (fresh 1))")
              .replace("[[row hit?]", "[[hit? row]"))
    named = automatic.replace("(delete row.items)", "(release row)").replace(
        "(defn step", "(defn release [row: Row]\n  (delete row.items))\n\n(defn step")
    if len({source, automatic, inferred_miss, second, named}) != 5:
        raise RuntimeError("fallback fixture changed, check variant edits")
    yield "automatic", automatic
    yield "slice", automatic.replace("[dynamic]int", "[]int")
    yield "inferred-miss", inferred_miss
    yield "second-slot", second
    yield "named-release", named
    yield "join", (HERE / "join/main.kvist").read_text()


def proc(code, name):
    match = re.search(rf"^{name} :: proc\(.*?^}}", code, re.M | re.S)
    if not match:
        raise RuntimeError(f"missing generated procedure {name}")
    return " ".join(match.group().split())


def check_exits(code, variant, warnings):
    step = proc(code, "step")
    release = "delete(row.items)"
    if variant in ("named-release", "join"):
        if not proc(code, "release").endswith("{ delete(row.items) }"):
            raise RuntimeError("unexpected release helper")
        release = "release(row)"
    if variant == "join":
        first = "if typed_ok { return typed_joined } release(typed_joined)"
        second = "if ok { return joined } release(joined) } return fresh(3)"
        if (first not in step or second not in step or step.index(first) >= step.index(second)
                or step.count("release(") != 2 or "delete(" in step):
            raise RuntimeError(f"unexpected cleanup in nested join\n{step}")
        caller = proc(code, "branches")
        results = ("skip", "first_hit", "second_hit", "miss")
    else:
        slots = "hit_p, row" if variant == "second-slot" else "row, hit_p"
        expected = f"{slots} := fast(ok) if hit_p {{ return row }} {release} }} return fresh(2)"
        if expected not in step or step.count("delete(") + step.count("release(") != 1:
            raise RuntimeError(f"{variant}: unexpected cleanup around early return\n{step}")
        caller = proc(code, "both_branches_return_an_owner")
        results = ("hit", "miss")
    automatic = variant != "explicit"
    if automatic and warnings:
        if "delete(" in caller:
            raise RuntimeError(f"{variant}: unproven ownership with cleanup\n{caller}")
        return False
    prefix = "defer " if automatic else ""
    expected_defers = len(results) if automatic else 0
    if caller.count("delete(") != len(results) or caller.count("defer ") != expected_defers:
        raise RuntimeError(f"{variant}: wrong caller cleanup count\n{caller}")
    for local in results:
        if f"{prefix}delete({local}.items)" not in caller:
            raise RuntimeError(f"{variant}: missing cleanup for {local}\n{caller}")
    return True


def check_controls(code, warnings):
    caller = proc(code, "inspect")
    if "delete(" in caller or "release(" in caller:
        raise RuntimeError("unsafe caller cleanup in compile-only controls")
    for name in ("mixed-fallback", "mixed-hit", "released", "transferred"):
        if not any("warning[KVO008/" in w and f"result from {name} " in w for w in warnings):
            raise RuntimeError(f"missing KVO008 for {name}")
    lines = (HERE / "controls/main.kvist").read_text().splitlines()
    expected = {i for i, line in enumerate(lines, 1) if line.strip() == "(return row))"}
    actual = {int(w.split(": warning[")[0].split(":")[-2]) for w in warnings
              if "warning[KVO003/" in w and "row.items" in w}
    if len(warnings) != 6 or len(expected) != 2 or actual != expected:
        raise RuntimeError("unexpected control diagnostics\n" + "\n".join(warnings))
    print("controls: 4 KVO008, 2 KVO003 on stale returns, no caller cleanup, compile only")


def check(work, compiler, require_clean):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))

    def invoke(*args):
        p = subprocess.run([compiler, *args, "--ownership-audit"], cwd=work, env=env,
                           capture_output=True, text=True, timeout=120)
        log = p.stdout + p.stderr
        if p.returncode or "+++ leak" in log or "[WARN " in log:
            raise RuntimeError(log)
        if args[0] == "test" and not ("Memory tracking is enabled" in log
                                      and "Finished 1 test " in log):
            raise RuntimeError(log)
        return [line for line in log.splitlines() if "warning[KVO" in line]

    generated = work / "generated"
    generated.mkdir()
    controls = generated / "controls.odin"
    warnings = invoke("compile", HERE / "controls/main.kvist", "-o", controls)
    check_controls(controls.read_text(), warnings)

    unresolved = []
    for variant, text in variants((HERE / "main.kvist").read_text()):
        path = work / f"{variant}.kvist"
        path.write_text(text)
        odin = generated / f"{variant}.odin"
        warnings = invoke("compile", path, "-o", odin)
        if warnings:
            expected_count = 4 if variant == "join" else 2
            if len(warnings) != expected_count or any(
                "warning[KVO008/" not in w or "result from step " not in w for w in warnings
            ):
                raise RuntimeError("\n".join(warnings))
            unresolved.append(variant)
        if not check_exits(odin.read_text(), variant, warnings):
            print(f"{variant}: {len(warnings)} KVO008, no caller cleanup, compile only")
            continue
        if invoke("test", path, "--track-memory") != warnings:
            raise RuntimeError(f"{variant}: compile and test diagnostics disagree")
        print(f"{variant}: {len(warnings)} KVO008, all paths passed with memory tracking")
    if require_clean and unresolved:
        raise SystemExit("unproven fallback ownership in " + ", ".join(unresolved))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve(), required=True)
    parser.add_argument("--require-clean", action="store_true",
                        help="require all seven positive variants to run without warnings")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-fallback-") as work:
        check(Path(work).resolve(), args.compiler, args.require_clean)
