"""Compare Ro Next's repeated active-agent scans with a single keyed reduction."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from verify import BUNDLE, MEMBERS, RO, ROOT, UPSTREAM, require


def indexed(source):
    start = source.index("(defn- active-agent-id-in?")
    end = source.index("(defn- project-family", start)
    source = source[:start] + (HERE / "actor-index.kvist.in").read_text() + "\n" + source[end:]
    for before, after in (
        ('(import arr ', '(import coll "kvist:coll")\n(import arr '),
        ("""  (let [result: Data []]
    (for [index (arr.range (data.count rows))]""",
         """  (let [result: Data [] active (zero (map string bool)) :defer]
    (when (and (= family "agent-profile") (> (data.count rows) 0))
      (discard (coll.by-key! actor-entry any-active (addr active) actors)))
    (for [index (arr.range (data.count rows))]"""),
        ("""(active-agent-id-in?
                actors (data.string (get row :actor-id)))""",
         "(get active (data.string (get row :actor-id)))"),
    ):
        require(source.count(before) == 1, before)
        source = source.replace(before, after)
    return source


def actor(name, kind="agent", active="true"):
    return (f'{{:id "{name}" :workspace-id "ws" :title "Example" :kind "{kind}" '
            f':active {active} :owner false :participation "none"}}')


def fixture(actors, profiles):
    rows = " ".join(f'{{:actor-id "{name}" :revision 1 :instruction-note-ids [] '
                    ':context-note-ids [] :modified-by "owner" :modified-operation-id "setup"}'
                    for name in profiles)
    return ('{:custom-kinds [] :extension-definitions [] :relationship-roles [] :statuses [] '
            f':actors [{" ".join(actors)}] :agent-profiles [{rows}] :saved-views [] :capture-presets []}}')


def cases():
    yield "empty", fixture([], []), 0
    active, retired = actor("agent-a"), actor("agent-a", active="false")
    for label, pair in (("first", [active, retired]), ("last", [retired, active])):
        yield label, fixture(pair + [actor("person", "human")], ["agent-a", "missing", "person"]), 1
    yield "missing profile", fixture([active], []), None
    yield "malformed actor", fixture([actor("agent-a", active='"yes"')], ["agent-a"]), None
    broken = fixture([active], ["agent-a"]).replace(":revision 1 ", "")
    yield "malformed profile", broken, None
    names = [f"agent-{i:03}" for i in range(64)]
    yield "first match only", fixture([active] + [actor(n, active="false") for n in names],
                                      ["agent-a"]), 1
    yield "64 matches", fixture([actor(n) for n in names], names), 64
    yield "64 misses", fixture([actor(n, active="false") for n in names], names), 0


def index_lifetimes(compiler, work, env, tracked):
    # Use the real actor projection and policy in the archived bundle package.
    module = (work / BUNDLE).with_name("key-lifetimes.kvist")
    controls = (HERE / "key-lifetimes.kvist.in").read_text()
    module.write_text(controls)
    suite = "key-tests/main.kvist"
    (work / suite).parent.mkdir()
    (work / suite).write_text((HERE / "key-tests.kvist.in").read_text())
    rows = [actor("agent-a"), actor("person", "human"), actor("agent-b"),
            actor("agent-a", active="false")]
    env["ACTOR_ROWS"] = "[" + " ".join(rows) + "]"
    updated = actor("agent-c")
    env["ACTOR_UPDATE"] = f"[{updated}]"
    env["ACTOR_INVALID"] = f"[{updated} " + actor("agent-d", active='"yes"') + "]"
    tracked(suite, 5, 1, optimized=True)
    print("Borrowed and copied actor IDs passed in debug and optimized builds with memory tracking.")

    # Change one callback at a time in the local decoders. Never run the invalid variants.
    for slot, before, after in (
        ("keys", "coll.by-key! all-actors", "coll.by-key! actor-entry"),
        ("values", "coll.by-key! actor-id observe-id", "coll.by-key! actor-id latest"),
    ):
        require(controls.count(before) == 1, before)
        module.write_text(controls.replace(before, after))
        result = subprocess.run([compiler, "compile", suite], cwd=work, env=env,
                                text=True, capture_output=True, timeout=180)
        require(result.returncode != 0 and "key-lifetimes.kvist:" in result.stderr and
                f"returned map {slot} borrow text from local Data" in result.stderr,
                result.stderr[-2000:] or f"compiler accepted local actor IDs as returned map {slot}")
        print(f"The compiler rejected map {slot} that would outlive their source.")


def compare(repo, compiler, work):
    env = dict(PATH=os.environ["PATH"], HOME=str(work), TMPDIR=str(work),
               KVIST_CACHE_DIR=str(work / "cache"), KVIST_ROOT=str(ROOT / "src/kvist"),
               GIT_NO_LAZY_FETCH="1")
    archive = subprocess.check_output(["git", "-C", repo, "archive", RO, *MEMBERS], env=env)
    subprocess.run(["tar", "-xf", "-"], cwd=work, env=env, input=archive, check=True)
    (work / "probe").mkdir()
    (work / "probe/main.kvist").write_text((HERE / "measure.kvist.in").read_text())

    def run(*args):
        result = subprocess.run(args, cwd=work, env=env, text=True, capture_output=True, timeout=180)
        require(result.returncode == 0, result.stderr + result.stdout)
        return result.stdout, result.stderr

    def check_tests(log, count, known_warnings):
        require(f"Finished {count} tests" in log and "All tests were successful" in log and
                "Memory tracking is enabled" in log and not any(
                    mark in log for mark in ("+++ leak", "+++ bad free", "[WARN ")), log[-2000:])
        warnings = [line for line in log.splitlines() if "warning[" in line]
        require(len(warnings) == known_warnings and all("warning[KVO008/" in line and
                "with-extracted-dependencies-v1" in line for line in warnings), warnings)

    def tracked(suite, count, known_warnings, optimized=False):
        generated = work / "lifetimes.odin"
        flags = ["--generated", generated] if optimized else []
        log = "".join(run(compiler, "test", suite, "--track-memory", "--ownership-audit", *flags))
        check_tests(log, count, known_warnings)
        if optimized:
            log = "".join(run("odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                              "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                              "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:lifetimes"))
            check_tests(log, count, 0)

    print("Ro Next", RO, "Kvist", run("git", "-C", ROOT, "rev-parse", "HEAD")[0].strip())
    print(run("odin", "version")[0].strip())
    module = work / BUNDLE
    original = module.read_text()
    baseline = {}
    for label, source in (("scan", original), ("by-key!", indexed(original))):
        module.write_text(source)
        tracked(UPSTREAM, 17, 2)
        print(label, "17 tracked tests passed, two known KVO008 warnings")
        run(compiler, "build", "probe/main.kvist", "--out", work / "export",
            "--generated", work / "export.odin")
        run("odin", "build", "export.odin", "-file", "-o:speed", "-warnings-as-errors",
            "-out:optimized")
        for name, snapshot, count in cases():
            (work / "input.edn").write_text(snapshot)
            for binary in ("export", "optimized"):
                output, errors = run(work / binary, "input.edn")
                report, metrics = output.removesuffix("\n").rsplit("\n", 1)
                require(not errors and report == baseline.setdefault(name, report), (name, errors, report))
                valid = report.startswith("{") and report.count(":actor-id ") == count
                require(report == "rejected" if count is None else valid, (name, report))
                print(label, binary, name, "allocations and peak bytes", metrics)
    index_lifetimes(compiler, work, env, tracked)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ro", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ro-keyed-") as directory:
        compare(args.ro.resolve(), args.compiler.resolve(), Path(directory).resolve())
