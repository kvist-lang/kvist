"""Check code generation and source evidence across CLI builds and import edits."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def check(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def same(left, right, label):
    differing = sorted(key for key in left.keys() | right.keys() if left.get(key) != right.get(key))
    check(not differing, f"{label} differs in {differing}")


def verify(compiler, work, cache, calls_overlay):
    # Both compilers see the same source paths, package names and library root.
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(cache))
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    app = work / "app"
    main, lib = app / "main.kvist", app / "parts/read.kvist"
    source, original = (HERE / "main.kvist").read_text(), (HERE / "parts/read.kvist").read_text()
    main.write_text(source)
    lib.write_text(original)
    stamp = lib.stat()
    output = work / "generated"
    timing = work / "time.json"

    def cli(*args, fresh=False, rejected=False):
        settings = dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env
        result = subprocess.run([compiler, *args], cwd=app, env=settings, text=True,
                                capture_output=True, timeout=90)
        check(result.returncode == (1 if rejected else 0), f"{args}: {result.stdout}{result.stderr}")
        return result

    def compile_graph(status, rejected=False):
        if output.exists():
            shutil.rmtree(output)
        output.mkdir()
        timing.unlink(missing_ok=True)
        result = cli("compile", main.name, "--packages", "--ownership-audit", "-o", output / "main.odin",
                     "--map", output / "main.map", "--timings-json", timing,
                     fresh=status == "disabled", rejected=rejected)
        metadata = json.loads(timing.read_text())
        check(metadata["cache_status"] == status, f"expected {status}, got {metadata}")
        files = {str(f.relative_to(output)): f.read_bytes() for f in output.rglob("*") if f.is_file()}
        return dict(files, stderr=result.stderr, stdout=result.stdout)

    def inspect(overlay=False):
        reports = {}
        for option, width in (("--locals", 9), ("--calls", 11)):
            if overlay and option == "--calls" and not calls_overlay:
                continue
            args = ("--source", work / "editor.tmp") if overlay else ()
            report = cli("lifetimes", main.name, option, *args).stdout
            check(all(len(row.split("\t")) == width for row in report.splitlines()), report)
            reports[option] = report
        return reports

    def observe(status, branch):
        cold = compile_graph(status)
        same(cold, compile_graph("hit"), "cache hit")
        same(cold, compile_graph("disabled"), "uncached graph")
        check(any(k.startswith("main.odin.packages/") for k in cold) and
              any(k.startswith("main.map.packages/") for k in cold), "missing package output")
        code, diagnostics = cold["main.odin"].decode(), cold["stderr"]
        check(diagnostics.count("warning[") == 1 and "main.kvist:21:22: warning[KVO008/" in diagnostics
              and "`page.items`" in diagnostics and
              f"{lib}:9:7: note: one cleanup path in dispose requires this condition to be {branch}" in diagnostics,
              diagnostics)
        check(code.count("defer delete(kvist_thread_") == 1 and
              "p__release(other = 7, xs = xs)" in code and "delete(xs)" not in code and
              "delete(page.items)" not in code, code)
        result = subprocess.run(["odin", "run", output / "main.odin", "-file", "-warnings-as-errors"],
                                cwd=work, text=True, capture_output=True, timeout=90)
        check(result.returncode == 0 and result.stdout.splitlines() == ["9", "10"],
              result.stdout + result.stderr)
        return cold | inspect()

    def edit(text):
        lib.write_text(text)
        os.utime(lib, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        check(lib.stat().st_size == stamp.st_size and lib.stat().st_mtime_ns == stamp.st_mtime_ns,
              "the control must preserve library size and timestamp")

    before = observe("miss", "true")
    local, calls = before["--locals"], before["--calls"]
    for detail in ("out[].items rebuilt by copy-row from row.items",
                   "out[].items[].values shares storage with row.items[].values",
                   "21\t22\tcleanup\tpage.items\t20\t9\tdelete\tpage",
                   "23\t20\tcleanup\txs\t22\t9\tdelete\txs"):
        check(detail in local, f"missing {detail!r} in {local}")
    for proc, line in (("dispose", 8), ("release", 11), ("sum", 14)):
        check(f"p.{proc}\tdirect\t{proc}\t{lib}\t{line}\t7\t" in calls, calls)
    check("result keys borrow argument 1 (requests)" in calls, calls)

    # A dependency changes without changing its signature, file size or mtime.
    inverted = original.replace("(if hot? (delete page.items) (return))",
                                "(if dry? (return) (delete page.items))")
    edit(inverted)
    after = observe("miss", "false")
    check(before["main.odin"] == after["main.odin"] and
          any(k.endswith("/package.odin") and v != after[k] for k, v in before.items()),
          "expected only the imported code to change")
    edit(inverted.replace("(println amount)", "(println source)"))
    bad = compile_graph("miss", rejected=True)
    same(bad, compile_graph("disabled", rejected=True), "rejected reader")
    check("c.merge-with returns an owned result" in bad["stderr"], bad["stderr"])
    edit(original)
    same(before, observe("hit", "true"), "restored dependency")

    # Keep the overlay path outside the package. Compare each unsaved report
    # with the same bytes saved under the original name.
    (work / "editor.tmp").write_text(source)
    unchanged = inspect(overlay=True)
    same(unchanged, {key: before[key] for key in unchanged}, "unchanged buffer")
    edited = source.replace("  (let [items (arr.into [dynamic]Item (slice row.items 0))]\n"
                            "    (Row :items items))", "  row")
    edited = edited.replace(":xs xs :other 7", ":other 7 :xs xs")
    edited = edited.replace(":keys requests :source scores", ":source scores :keys requests")
    (work / "editor.tmp").write_text(edited)
    overlay = inspect(overlay=True)
    check(main.read_text() == source, "inspection saved the overlay")
    same(inspect(), {key: before[key] for key in ("--calls", "--locals")}, "disk while editing")
    main.write_text(edited)
    saved = inspect()
    same(overlay, {key: saved[key] for key in overlay}, "unsaved buffer")
    check("out[].items shares storage with row.items via copy-row" in saved["--locals"] and
          "22\t29\tcleanup\txs\t21\t9\tdelete\txs" in saved["--locals"], saved["--locals"])
    check("result keys borrow argument 2 (requests)" in saved["--calls"], saved["--calls"])
    main.write_text(source)
    same(inspect(), {key: before[key] for key in saved}, "restored caller")
    return {"initial": before, "edited": after, "rejected": bad, "saved": saved}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--calls-overlay", action="store_true",
                        help="also compare unsaved --calls on the candidate")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-evidence-") as temp:
        work = Path(temp).resolve()
        (work / "app/parts").mkdir(parents=True)
        if args.baseline:
            baseline = verify(args.baseline.resolve(), work, work / "baseline-cache", False)
        candidate = verify(args.compiler.resolve(), work, work / "candidate-cache", args.calls_overlay)
        print("Verified reordered cleanup, guarded disposal, reader invalidation and row storage.")
        if args.baseline:
            for stage in candidate:
                same(baseline[stage], candidate[stage], stage)
            print("Generated Odin, source maps, diagnostics and lifetime reports agree across compilers.")
