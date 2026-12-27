"""Compare generated integers with ordinary calls and exercise failure recovery."""

import argparse
from itertools import product
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FLAGS = ("-define:KVIST_EXPERIMENTAL_DERIVATION=true", "-define:KVIST_EXPERIMENTAL_BUILD_CALL=true")
INPUTS = (-13, -1, 0, 1, 14, 42)
EXPECTED = (-32, 4, 7, 10, 49, 133)


def check_target_width(work, run, typed):
    # Both inputs produce true on a 64-bit host. Only the second square
    # overflows signed 32-bit arithmetic, though the final result is bool.
    src = work / "width/main.kvist"
    src.parent.mkdir()
    library = src.parent / "lib/width.kvist"
    library.parent.mkdir()
    template = """(package lib)
(defstruct Row [id: int])
(defn positive-square? [n: int] -> bool (> (* n n) 0))
(defmacro emit [T f n]
  (let [v (build-call positive-square? n)]
    `(defn ~f [] -> bool ~v)))
(derive emit Row positive? INPUT)
"""
    if typed:
        template = """(package lib)
(defn positive-square? [n: int] -> bool (> (* n n) 0))
(defn positive? [] -> bool (comptime (positive-square? INPUT)))
"""
    src.write_text('(package main)\n(import w "./lib")\n(defn main [] (println (w.positive?)))\n', encoding="utf-8")
    diagnostic = "Kvist build-call requires a 64-bit int on this target"
    # An imported derivation must retain the requirement across package
    # snapshots and lose it again when the narrow input is restored.
    for n in (46340, 46341, 46340):
        library.write_text(template.replace("INPUT", str(n)), encoding="utf-8")
        if typed and n == 46341:
            # The portable evaluator currently rejects the intermediate
            # before target selection, even when its result is a boolean.
            for fresh in (False, True):
                run("frontend-check", src, fresh=fresh,
                    failure=("width.kvist:3:", "requires an int wider than 32 bits", "(positive-square? 46341)"))
            continue
        for mode in ([], ["--packages"]):
            out = work / ("packages" if mode else "flat") / "main.odin"
            out.parent.mkdir(exist_ok=True)
            run("compile", src, *mode, "-o", out)
            for target in ("linux_amd64", "linux_i386"):
                result = subprocess.run(["odin", "check", out, "-file", "-target:" + target],
                                        capture_output=True, text=True, timeout=120)
                reject = n == 46341 and target == "linux_i386"
                if bool(result.returncode) != reject or (reject and diagnostic not in result.stderr):
                    raise RuntimeError(f"unexpected {target} result for {mode}, {n}: {result.stderr}")


def check_guards(work, run, typed):
    # Reuse one plan for all quadrants, equal inputs and both zero divisors.
    shutil.copytree(HERE / "guards", work / "guards",
                    ignore=shutil.ignore_patterns("derive.kvist") if typed else None)
    src = work / "pairs/main.kvist"
    src.parent.mkdir()
    pairs = list(product(range(-6, 7), repeat=2))
    lines = ["(package main)", '(import guards "../guards")']
    if not typed:
        lines.append("(defstruct Sample [x: int, y: int])")
        lines.extend(f"(derive guards.computed Sample answer{i} {x} {y})" for i, (x, y) in enumerate(pairs))
    lines.append("(defn main []")
    for i, (x, y) in enumerate(pairs):
        call = f"(guards.mix {x} {y})"
        answer = f"(comptime {call})" if typed else f"(answer{i})"
        lines.append(f"  (println {answer} {call})")
    src.write_text("\n".join(lines) + ")\n", encoding="utf-8")
    results = run("run", src).stdout.splitlines()
    if len(results) != len(pairs):
        raise RuntimeError(f"expected {len(pairs)} pairs, got {len(results)}")
    for inputs, row in zip(pairs, results):
        generated, native = map(int, row.split())
        if generated != native:
            raise RuntimeError(f"mix{inputs}: generated {generated}, native {native}")


def check_session(work, run, typed):
    session = work / "live/session.kvist"
    session.parent.mkdir()
    generator = """(defmacro scored [f: Symbol n: int]
  (let [answer (score n)]
    `(defn ~f [] -> int ~answer)))
(scored result 0)""" if typed else """(defstruct Row [id: int])
(defmacro scored [T f n]
  (let [answer (build-call score n)]
    `(defn ~f [] -> int ~answer)))
(derive scored Row result 0)"""
    source = f"""(package main)
(defn score [x: int] -> int (+ 7 x))
{generator}
"""
    session.write_text(source, encoding="utf-8")
    show = "(println (result))"
    requests = {"read": show, "bad": "(defn score [x: int] -> int (/ 3 x))", "same": show,
                "edit": "(defn score [x: int] -> int (if (= x 0) 8 (/ 3 x)))", "new": show}
    stdin = "".join(json.dumps(dict(id=k, op="eval", source=v)) + "\n" for k, v in requests.items())
    reply = run("repl", session, "--protocol", "jsonl", stdin=stdin)
    events = [json.loads(line) for line in reply.stdout.splitlines()]
    for key in requests:
        responses = [e for e in events if e["id"] == key]
        if [e["success"] for e in responses if e["kind"] == "complete"] != [key != "bad"]:
            raise RuntimeError(f"unexpected completion for {key}: {responses}")
        if key == "bad":
            errors = [d for e in responses if e["kind"] == "diagnostics" for d in e["diagnostics"]]
            if ([(d["severity"], d["line"]) for d in errors] != [("error", len(source.splitlines())), ("note", 1)]
                    or "division by zero in score" not in errors[0]["message"]):
                raise RuntimeError(f"missing expression diagnostic: {errors}")
        if requests[key] == show:
            text = "".join(e["text"] for e in responses if e["kind"] == "stream-output")
            if text.strip() != ("8" if key == "new" else "7"):
                raise RuntimeError(f"unexpected value for {key}: {text!r}")


def verify(work, compiler, typed=False):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        flags = ("-define:KVIST_EXPERIMENTAL_TYPED_MACROS=true",) if typed else FLAGS
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", *flags, "-out:" + str(compiler)],
                       cwd=ROOT, env=env, check=True, timeout=180)
    entry = Path("typed/main.kvist" if typed else "main.kvist")
    src = work / "integers" / entry
    src.parent.mkdir(parents=True)
    shutil.copyfile(HERE / entry, src)
    helper = work / "helper/score.kvist"
    helper.parent.mkdir()
    shutil.copyfile(HERE.parent / "helper/score.kvist", helper)

    def run(*args, stdin=None, failure=(), fresh=False):
        p = subprocess.run([compiler, *args], cwd=work, text=True, capture_output=True, input=stdin,
                           env=dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env, timeout=180)
        if bool(p.returncode) != bool(failure) or any(s not in p.stderr for s in failure):
            raise RuntimeError(f"{args}: {p.stdout}{p.stderr}")
        return p

    def check(delta, cache):
        values = [n + delta for n in EXPECTED]
        scores = " ".join(map(str, values))
        result = run("run", src, "--explain-cache")
        if result.stdout.splitlines() != [scores, scores, "2 0 2 0"] or "cache: " + cache not in result.stderr:
            raise RuntimeError(result.stdout + result.stderr)
        for n, value in zip(INPUTS, values):
            request = f"(comptime (helper.score {n}))" if typed else f"(derive scored Row answer {n})"
            form = run("macroexpand", src, request).stdout.strip()
            expected = str(value) if typed else f"(defn answer [] -> int {value})"
            if form != expected:
                raise RuntimeError(form)
        warm = run("compile", src, "--map", work / "warm.map")
        fresh = run("compile", src, "--map", work / "fresh.map", fresh=True)
        if warm.stdout != fresh.stdout or (work / "warm.map").read_bytes() != (work / "fresh.map").read_bytes():
            raise RuntimeError("warm and fresh output differ")
        return warm.stdout

    original = helper.read_text(encoding="utf-8")
    stamp = helper.stat()

    def change(expr):
        helper.write_text(original.replace("(+ scaled 7)", expr), encoding="utf-8")
        os.utime(helper, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    baseline = check(0, "miss")
    change("(+ scaled 8)")
    if check(1, "miss") == baseline:
        raise RuntimeError("edit did not change generated code")
    change("(/ 1 scaled)")
    request = "(def c (comptime (helper.score 0)))" if typed else "(derive scored Row c 0)"
    run("frontend-check", src, failure=("division by zero in helper.score", request,
                                        "score.kvist:5:5: note:", "(/ 1 scaled)"))
    change("(if true n (size-of int))")
    run("frontend-check", src, failure=("unsupported call to size-of",))
    change("(+ scaled 7)")
    if check(0, "hit") != baseline:
        raise RuntimeError("restored source changed the output")
    check_target_width(work, run, typed)
    check_guards(work, run, typed)
    check_session(work, run, typed)
    print("Generated integers match native calls including 169 guarded pairs. Cache edits, mapped errors and REPL recovery passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    parser.add_argument("--typed", action="store_true", help="Use only the typed macro experiment")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-integers-") as temp:
        verify(Path(temp).resolve(), args.compiler, args.typed)
