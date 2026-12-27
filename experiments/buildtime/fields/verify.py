"""Check that edits to a typed key helper update both call sites on a warm cache."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FLAGS = ("-define:KVIST_EXPERIMENTAL_DERIVATION=true", "-define:KVIST_EXPERIMENTAL_BUILD_CALL=true")


def check_repl(work, library, run):
    # Place the library and the request in one context so an evaluation
    # can replace the ordinary helper while keeping the same generator.
    session = work / "interactive/session.kvist"
    session.parent.mkdir()
    session.write_text(library.replace("(package fields)", '(package main)\n(import edn "kvist:edn")') +
                       "\n(defstruct Row [user-id: int])\n(derive encoder Row encode)\n"
                       "(derive public-encoder Row public-view)\n", encoding="utf-8")
    show = "(do (edn.prn (encode (Row 7))) (edn.prn (public-view (Row 7))))"
    requests = {"before": show, "rename": '(defn wire-key [field: string] -> string "pk")', "after": show}
    stdin = "".join(json.dumps(dict(id=key, op="eval", source=form)) + "\n" for key, form in requests.items())
    result = run("repl", session, "--protocol", "jsonl", stdin=stdin)
    events = [json.loads(line) for line in result.stdout.splitlines()]
    for key in requests:
        responses = [event for event in events if event["id"] == key]
        completed = [event["success"] for event in responses if event["kind"] == "complete"]
        if completed != [True]:
            errors = [r["diagnostics"] for r in responses if r["kind"] == "diagnostics"]
            raise RuntimeError(f"REPL request {key} failed: {errors}")
        if key != "rename":
            text = "".join(event["text"] for event in responses if event["kind"] == "stream-output")
            expected = "{:id 7}\n{:id 7}" if key == "before" else "{:pk 7}\n{}"
            if text.strip() != expected:
                raise RuntimeError(f"REPL request {key} returned {text!r}, expected {expected!r}")


def verify(work, cli):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if cli is None:
        cli = work / ("kvist.exe" if os.name == "nt" else "kvist")
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", *FLAGS, "-out:" + str(cli)],
                       cwd=ROOT, env=env, check=True, timeout=180)
    shutil.copytree(HERE / "library", work / "library")
    shutil.copytree(HERE / "tests", work / "tests")
    helper = work / "library/fields.kvist"
    src = work / "main.kvist"
    src.write_text("""(package main)
(import fields "library")
(import edn "kvist:edn")
(defstruct User [user-id: i64, name: string, active?: bool])
(derive fields.encoder User encode)
(defn main []
  (println (fields.wire-key "user-id"))
  (edn.prn (encode (User 7 "Åse" true))))
""", encoding="utf-8")

    def run(*args, failure=None, fresh=False, stdin=None):
        options = dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env
        p = subprocess.run([cli, *args], cwd=work, env=options, input=stdin, text=True, capture_output=True, timeout=180)
        log = p.stdout + p.stderr
        if failure:
            if not p.returncode or failure not in log:
                raise RuntimeError(f"Expected {failure!r} from {args}: {log}")
        elif p.returncode or "warning[KVO" in log:
            raise RuntimeError(f"{args} failed: {log}")
        return p

    tests = run("test", work / "tests/main.kvist", "--track-memory", "--ownership-audit")
    for marker in ("Finished 3 tests", "Memory tracking is enabled"):
        if marker not in tests.stdout + tests.stderr:
            raise RuntimeError(f"Missing test result: {marker}")
    original = helper.read_text(encoding="utf-8")
    stamp = helper.stat()

    def replace(text):
        helper.write_text(text, encoding="utf-8")
        os.utime(helper, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    def compare(key, status):
        output = run("run", src, "--explain-cache", "--ownership-audit")
        expected = key + '\n{:' + key + ' 7 :name "Åse" :is-active true}'
        if output.stdout.strip() != expected or "cache: " + status not in output.stderr:
            raise RuntimeError(output.stdout + output.stderr)
        form = run("macroexpand", src, "(derive fields.encoder User generated)").stdout.strip()
        if form != "(defn generated [row: User] -> Data {:" + key + " row.user-id :name row.name :is-active row.active?})":
            raise RuntimeError(form)
        projection = run("macroexpand", src, "(derive fields.public-encoder User public-view)").stdout.strip()
        if projection != "(defn public-view [row: User] -> Data {:" + key + " row.user-id :name row.name})":
            raise RuntimeError(projection)
        compiled = run("compile", src, "--map", work / "warm.map")
        fresh = run("compile", src, "--map", work / "fresh.map", fresh=True)
        if compiled.stdout != fresh.stdout or (work / "warm.map").read_bytes() != (work / "fresh.map").read_bytes():
            raise RuntimeError("warm code or source map differs from a fresh compile")
        return compiled.stdout

    baseline = compare("id", "miss")
    compare("id", "hit")
    replace(original.replace('"id"', '"pk"'))
    edited = compare("pk", "miss")
    if baseline == edited:
        raise RuntimeError("the helper edit did not change generated code")
    compare("pk", "hit")
    # Only rename one output key. The predicate still compares against
    # "id", so it must exclude that field after this indirect change.
    replace(original.replace('"id"', '"pk"', 1))
    projected = run("macroexpand", src, "(derive fields.public-encoder User public-view)").stdout.strip()
    if projected != "(defn public-view [row: User] -> Data {:name row.name})":
        raise RuntimeError(projected)
    # Reject the unsupported call even in the branch no field name selects.
    replace(original.replace('"id"', '(if (= field "never") (strings.clone field) "id")', 1))
    run("frontend-check", src, failure="build-call requires a pure scalar")

    # A balanced tree hits the node budget without reaching the depth
    # limit. A chain reaches the depth limit well below 512 nodes.
    def tree(levels):
        expr = "field"
        for _ in range(levels):
            expr = f'(if (= field "x") {expr} {expr})'
        return expr

    def chain(levels):
        return '(if (= field "x") "unused" ' * levels + "field" + ")" * levels

    start = original.index("(defn wire-key ")
    end = original.index("(defmacro- entry ")
    unsupported = "build-call requires a pure scalar"
    for params, body, failure in [
        ("field: int", '"x"', "argument 1 must be int"),
        ("field: string, n: int", "field", "expects 2 arguments"),
        ("field: string", tree(6), None),
        ("field: string", tree(7), unsupported),
        ("field: string", chain(63), None),
        ("field: string", chain(64), unsupported),
    ]:
        replace(original[:start] + f"(defn wire-key [{params}] -> string {body})\n" + original[end:])
        run("frontend-check", src, failure=failure)
    replace(original)
    if compare("id", "hit") != baseline:
        raise RuntimeError("the restored source did not reproduce the original build")
    check_repl(work, original, run)
    print("Generated and runtime keys agree. Warm edits, limits, effect rejection, recovery and REPL redefinition passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-field-keys-") as temp:
        verify(Path(temp).resolve(), args.compiler)
