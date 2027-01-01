"""Build and exercise an offline configuration preview with an installed Kvist."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RO = "f6ef5a3bed0d97ea608a30b6da8d2ae42cf821d7"
BUNDLE = "src/target_config_bundle/bundle.kvist"
PLAN = "src/target_config_plan/plan.kvist"
UPSTREAM = "tests/target-config-bundle-test.kvist"
MEMBERS = (BUNDLE, PLAN, "src/target_domain/domain.kvist", UPSTREAM)
APP = "cli/main.kvist"
LIB = "preview/preview.kvist"


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def with_single(source):
    """Replace just the pinned planner's final field classification."""
    start = source.index('          (cond\n            (= (data.count fields) 0)')
    end = source.index('\n\n(defn- append-action!', start)
    branch = """          (let [[field status] (coll.single fields)]
            (cond
              (= status .Empty) (action-row family id "no-op" "ok" fields)
              (and (= status .One) (= (data.string field) ":order"))
                (action-row family id "reorder" "ok" fields)
              :else (action-row family id "update" "ok" fields))))))))"""
    return (source[:start].replace('(import arr ', '(import coll "kvist:coll")\n(import arr ', 1)
            + branch + source[end:])


def verify(repo, work):
    install, app = work / "standard", work / "project"
    app.mkdir()
    (work / "home").mkdir()
    env = dict(PATH=os.environ["PATH"], HOME=str(work / "home"), GIT_NO_LAZY_FETCH="1",
               TMPDIR=str(work), KVIST_CACHE_DIR=str(work / "cache"), CONFIG_FIXTURES=str(app))
    cli = install / "bin/kvist"
    binary = app / "config"

    def run(*args, status=0):
        result = subprocess.run(args, cwd=app, env=env, capture_output=True, text=True, timeout=600)
        log = result.stdout + result.stderr
        require(result.returncode == status, f"{args} returned {result.returncode}\n{log[-2000:]}")
        for line in log.splitlines():
            if "warning[KVO" in line:
                require("warning[KVO008/" in line and (
                    "bundle.kvist:1221:30:" in line or "target-config-bundle-test.kvist:432:28:" in line), line)
        return result

    print("Kvist", run("git", "-C", ROOT, "rev-parse", "HEAD").stdout.strip())
    print("Ro Next", RO)
    print(run("odin", "version").stdout.strip())
    archive = subprocess.check_output(["git", "-C", repo, "archive", RO, *MEMBERS], env=env)
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=app, env=env, check=True)
    for directory in ("cli", "preview", "checks"):
        shutil.copytree(HERE / directory, app / directory)
    shutil.copyfile(HERE / "snapshot.edn", app / "snapshot.edn")
    print("Installing the standard compiler and packages in a clean directory...")
    run("sh", ROOT / "scripts/install.sh", install)
    require(run(cli, "root").stdout.strip() == str(install), "unexpected package root")

    def build(label, expected):
        timings = work / "build.json"
        result = run(cli, "build", APP, "--out", binary, "--ownership-audit", "--timings-json", timings)
        report = json.loads(timings.read_text())
        require(report["cache_status"] == expected, (label, report))
        print(f"{label}: {expected}, {report['total_ms']:.0f} ms, {report['packages_reused']} packages reused")
        return result.stderr

    def config(*args, status=0, error=""):
        result = run(binary, *args, status=status)
        if error:
            require(error in result.stderr and not result.stdout, result)
        else:
            require(not result.stderr, result)
        return result.stdout

    cold = build("cold", "miss")
    exported = config("export", "snapshot.edn")
    require("museum-demo" not in exported and "curator" not in exported and ":authority" not in exported,
            "local fields in portable document")
    require(build("warm", "hit") == cold, "build diagnostics changed")
    require(config("export", "snapshot.edn") == exported, "different export on warm build")
    (app / "bundle.edn").write_text(exported)
    for name, old, new in (
        ("rename", '"On loan"', '"Visiting another museum"'),
        ("reorder", ":order 2", ":order 3"),
        ("immutable", ":status-enabled true", ":status-enabled false"),
        ("bad", ':item-kind "kind-exhibit"', ':item-kind "kind-missing"'),
    ):
        require(exported.count(old) == 1, old)
        (app / f"{name}.edn").write_text(exported.replace(old, new))
    renamed = (app / "rename.edn").read_text()
    (app / "both.edn").write_text(renamed.replace(":order 2", ":order 3"))
    (app / "broken.edn").write_text("{")
    # Without the placeholder, assoc appends :current after :dependencies.
    raw = (app / "snapshot.edn").read_text()
    (app / "unordered.edn").write_text(raw.replace(" :current nil", ""))
    originals = {p: p.read_bytes() for p in app.glob("*.edn")}

    require(config("validate", "bundle.edn") == "valid\n", "failed round trip")
    baseline = config("plan", "bundle.edn", "snapshot.edn")
    require(baseline.count(':action "no-op"') == 2 and ":blocked false" in baseline, baseline)
    edited = config("plan", "rename.edn", "snapshot.edn")
    require(edited.count(':action "update"') == 1 and ':fields [":label"]' in edited, edited)
    reordered = config("plan", "reorder.edn", "snapshot.edn")
    require(':action "reorder"' in reordered and ':fields [":order"]' in reordered, reordered)
    both = config("plan", "both.edn", "snapshot.edn")
    require(':action "update"' in both and ':fields [":label" ":order"]' in both, both)
    blocked = config("plan", "immutable.edn", "snapshot.edn", status=3)
    require(":blocked true" in blocked and "immutable-semantic-mismatch" in blocked, blocked)
    config("validate", "broken.edn", status=1, error="unterminated")
    config("plan", "bundle.edn", "unordered.edn", status=1, error="unordered.edn: invalid-evidence")
    invalid = "invalid-internal-reference"
    for args in (("validate", "bad.edn"), ("plan", "bad.edn", "snapshot.edn")):
        config(*args, status=1, error=f"bad.edn: {invalid}")
    print("Rename plan:", edited.strip())
    print("No-op, blocked update, malformed EDN, missing reference and wrong field order checked.")

    def test(suite, count):
        result = run(cli, "test", suite, "--track-memory", "--ownership-audit")
        log = result.stdout + result.stderr
        require(f"Finished {count} tests" in log and "All tests were successful" in log
                and "Memory tracking is enabled" in log
                and not any(m in log for m in ("+++ leak", "+++ bad free", "[WARN ")), log[-1200:])
        print(f"{suite}: {count} tracked tests, {log.count('warning[KVO008/')} known KVO008 sites")

    test(UPSTREAM, 17)
    test("checks/main.kvist", 5)

    # Change only the archived planner. Compare entire reports, including :fields,
    # then restore the source and binary before checking navigation and edits.
    planner = app / PLAN
    original_plan = planner.read_text()
    try:
        planner.write_text(with_single(original_plan))
        build("coll.single", "miss")
        for name, expected in (("bundle", baseline), ("rename", edited), ("reorder", reordered),
                               ("both", both), ("immutable", blocked)):
            actual = config("plan", f"{name}.edn", "snapshot.edn", status=3 if name == "immutable" else 0)
            require(actual == expected, (name, expected, actual))
        test(UPSTREAM, 17)
        test("checks/main.kvist", 5)
        print("coll.single preserved all five plans.")
    finally:
        planner.write_text(original_plan)
    require(build("original planner", "hit") == cold, "restored planner diagnostics changed")

    # Check an unsaved buffer after adding one line above the real call.
    preview = app / LIB
    source = preview.read_text()
    name = "plan.plan-v1"
    line = next(n for n, row in enumerate(source.splitlines(), 1) if name in row)
    column = source.splitlines()[line - 1].index(name) + 1
    buffer = work / "buffer.kvist"
    buffer.write_text(";; unsaved\n" + source)
    require(PLAN in run(cli, "lookup", LIB, name).stdout, "missing imported signature")
    pos = ("--line", str(line + 1), "--column", str(column), "--source", buffer, "--root", ".")
    require(f"{PLAN}:449:7" in run(cli, "xref", LIB, name, *pos).stdout, "wrong unsaved definition")
    refs = run(cli, "references", LIB, name, *pos).stdout
    require(UPSTREAM in refs and f"{LIB}:{line + 1}:{column}" in refs, "missing callers")
    require(run(cli, "eval", LIB, "(bundle.validation-code-text .Invalid-Internal-Reference)").stdout.strip()
            == invalid, "evaluation did not use imported package")
    try:
        preview.write_text(source.replace(name, "plan.plan-v9"))
        failure = run(cli, "check", APP, status=1).stderr
        require(f"{LIB}:{line}:{column}:" in failure and "plan.plan-v9" in failure, failure)
    finally:
        preview.write_text(source)
    print("Lookup, unsaved definition and references, evaluation and mapped typo passed.")

    # Edit a library used by both client packages, preserving size and modification time.
    module = app / BUNDLE
    original, stat = module.read_bytes(), module.stat()
    replacement = "missing-internal-reference"
    require(original.count(invalid.encode()) == 1 and len(invalid) == len(replacement), "unexpected source")
    times = (stat.st_atime_ns, stat.st_mtime_ns)
    try:
        module.write_bytes(original.replace(invalid.encode(), replacement.encode()))
        os.utime(module, ns=times)
        build("edited import", "miss")
        config("validate", "bad.edn", status=1, error=f"bad.edn: {replacement}")
    finally:
        module.write_bytes(original)
        os.utime(module, ns=times)
    require(build("restored", "hit") == cold, "restored diagnostics changed")
    config("validate", "bad.edn", status=1, error=f"bad.edn: {invalid}")
    require(config("export", "snapshot.edn") == exported, "snapshot changed")
    require(config("plan", "bundle.edn", "snapshot.edn") == baseline, "plan changed")
    require(all(p.read_bytes() == data for p, data in originals.items()), "an input was modified")
    print("Original files, export and plan preserved.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True, help="local clone containing the pinned Ro Next revision")
    parser.add_argument("--keep", action="store_true", help="leave the private temporary installation and project for inspection")
    args = parser.parse_args()
    work = Path(tempfile.mkdtemp(prefix="kvist-preview-")).resolve()
    try:
        verify(args.ro.resolve(), work)
    finally:
        if args.keep:
            print("Private scratch directory:", work)
        else:
            shutil.rmtree(work)


if __name__ == "__main__":
    main()
