"""Run the repository's Datalog boundary and its formatter with an imported reader."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
VEV = "2dce405cecddb41ad7b87f5dd9276ca31c97fc1e"


def ownership_report(work, stderr):
    """Keep field-level warnings separate even when they share a source position."""
    def position(name, row, col):
        try:
            source = (work / name).resolve().relative_to(work)
        except ValueError:
            raise RuntimeError(f"diagnostic outside staged source: {name}") from None
        if source.parts[:2] not in (("src", "vev"), ("src", "vev_app")):
            raise RuntimeError(f"unexpected ownership diagnostic: {name}")
        return f"{source.as_posix()}:{row}:{col}"

    warnings = []
    pending = None
    for line in stderr.splitlines():
        if "warning[KVO" in line:
            match = re.fullmatch(r"(.+):(\d+):(\d+): warning\[(KVO\d+/[\w-]+)(, conservative)?\]: (.+)", line)
            if not match:
                raise RuntimeError(f"unrecognized ownership warning: {line}")
            name, row, col, category, conservative, message = match.groups()
            pending = dict(location=position(name, row, col), category=category,
                           conservative=bool(conservative), message=message)
            warnings.append(pending)
        elif ": note: one cleanup path" in line:
            guard = re.fullmatch(
                r"(.+):(\d+):(\d+): note: one cleanup path(?: in (\S+))? requires this condition to be (true|false)",
                line)
            if not guard or not pending or not pending["category"].startswith("KVO008/"):
                raise RuntimeError(f"unexpected cleanup note: {line}")
            name, row, col, procedure, value = guard.groups()
            pending["cleanup_guard"] = dict(location=position(name, row, col), procedure=procedure,
                                            required=value == "true")
            pending = None
        elif re.search(r":\d+:\d+: (?:note|error|warning)\b", line):
            pending = None

    def counts(entries):
        return dict(total=len(entries), conservative=sum(w["conservative"] for w in entries),
                    locations=len({w["location"] for w in entries}))

    categories = sorted({w["category"] for w in warnings})
    by_category = {c: counts([w for w in warnings if w["category"] == c]) for c in categories}
    warnings.sort(key=lambda w: (w["location"], w["category"], w["conservative"], w["message"]))
    guards = [w["cleanup_guard"] for w in warnings if "cleanup_guard" in w]
    return dict(vev_revision=VEV, **counts(warnings), by_category=by_category,
                guarded_fields=len(guards), guard_locations=len({g["location"] for g in guards}),
                warnings=warnings)


def trace_producer(work, compiler, env):
    source = work / "src/vev/query_resident_rule_memo.kvist"
    # Check the actual package selection before expansion. Inspect the
    # directory without adding a synthetic anchor to the pinned sources.
    for flag, selection in (([], "excluded"), (["--directory"], "directory")):
        context = subprocess.check_output([compiler, "package-context", source, *flag],
                                          cwd=work, env=env, text=True, timeout=120)
        sibling = source.with_name("core.kvist")
        row = f'{sibling}\t3\t1\tvev\t{selection}\timport\t(import arr "kvist:arr")'
        if row not in context.splitlines():
            raise RuntimeError(f"unexpected package selection, missing {row}")
    report = subprocess.check_output([compiler, "lifetimes", source, "--locals", "--directory"],
                                     cwd=work, env=env, text=True, timeout=240)
    expected = {(f"deduped.{field}", kind)
                for field in ("attr_index", "attr_sources", "attrs", "tuples", "typed_columns")
                for kind in ("delete", "transfer")}
    for line in report.splitlines()[1:]:
        _, row, col, proc, local, binding, start, kind, detail = line.split("\t")
        if (proc != "query-relation-dedupe-typed" or not local.startswith("deduped.")
                or kind not in ("delete", "transfer")):
            continue
        site = ("701", "30", "true") if kind == "delete" else ("703", "13", "false")
        if ((local, kind) not in expected or (binding, start) != ("697", "9")
                or (row, col) != site[:2] or " at 695:9 false]" not in detail
                or not detail.endswith(f" at 700:11 {site[2]}]")):
            raise RuntimeError(f"unexpected producer event: {line}")
        expected.remove((local, kind))
    if expected:
        raise RuntimeError(f"missing producer events: {sorted(expected)}")
    print("Vev dedupe producer verified five guarded deletes and five transfers.")


def check(work, repo, compiler=None, report_path=None, trace=False):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
               GIT_NO_LAZY_FETCH="1")

    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args], env=env)

    paths = git("ls-tree", "-r", "--name-only", VEV, "--", "src/vev", "src/vev_app")
    for name in paths.decode().splitlines():
        if name.endswith((".kvist", ".odin")):
            target = work / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(git("show", f"{VEV}:{name}"))

    benchmark = (ROOT / "benchmarks/data_consumers.kvist").read_text()
    setup = benchmark[benchmark.index("(def contact-schema"):benchmark.index("(defn profile-vev-transaction")]
    boundary = benchmark[benchmark.index("(defstruct Contact-Summary"):benchmark.index("(defn contact-card")]
    entry = (HERE / "main.kvist").read_text()
    marker = ";; The driver inserts the original transaction and typed boundary here."
    (work / "main.kvist").write_text(entry.replace(marker, setup + boundary))
    shutil.copytree(HERE / "reader", work / "reader")
    if not compiler:
        compiler = work / "kvist"
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
                        "-thread-count:2", f"-out:{compiler}"], cwd=work, env=env, check=True, timeout=180)
    p = subprocess.run([compiler, "run", "main.kvist", "--ownership-audit"], env=env, cwd=work,
                       text=True, capture_output=True, timeout=240)
    if p.returncode or p.stdout.strip() != "at [:contacts 0 :score]: 256 outside u8":
        raise RuntimeError(p.stdout + p.stderr[-3200:])
    report = ownership_report(work, p.stderr)
    if report_path:
        report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"{report['conservative']} conservative warnings, {report['locations']} distinct positions.")
        print(f"{report['guarded_fields']} field warnings point to "
              f"{report['guard_locations']} distinct cleanup conditions.")
        for category, counts in report['by_category'].items():
            print(f"{category} {counts['total']} warnings, {counts['conservative']} conservative, "
                  f"{counts['locations']} positions")
    print(f"Vev {VEV[:8]} passed, including the original contact boundary ({report['total']} upstream warnings).")
    print(p.stdout.strip())
    if trace:
        trace_producer(work, compiler, env)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vev", type=Path, required=True)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    parser.add_argument("--trace-producer", action="store_true",
                        help="also verify both exits in the original Vev dedupe producer")
    parser.add_argument("--ownership-report", type=Path, metavar="FILE",
                        help="write ownership counts and staged source locations as JSON")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-reader-vev-") as work:
        check(Path(work).resolve(), args.vev.resolve(), args.compiler, args.ownership_report, args.trace_producer)
