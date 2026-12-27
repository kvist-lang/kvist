"""Compare generated transforms, then edit an imported rule on a warm package graph."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(compiler, work):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, error=None, fresh=False, stdin=None):
        settings = dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env
        result = subprocess.run(args, cwd=ROOT, env=settings, capture_output=True,
                                text=True, input=stdin, timeout=120)
        if error is None:
            if result.returncode:
                raise RuntimeError(result.stdout + result.stderr)
        elif result.returncode == 0 or error not in result.stderr:
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors", "-out:" + str(compiler))
    run(compiler, "test", HERE / "main.kvist", "--track-memory", "--ownership-audit")

    source = work / "app"
    source.mkdir()
    main = source / "main.kvist"
    out = work / "main.odin"
    rules = "(comp (filter over-one?) (map twice))"
    # Keep the file path and consumer identical. Neither declaration needs a
    # runtime binding, and the generated loop should match the inline control.
    programs = [
        ("", rules),
        ("(deftransform selected (filter over-one?) (map twice))", "selected"),
        (f"(def selected {rules})", "selected"),
    ]
    generated = []
    for definition, transform in programs:
        main.write_text(f"""(package main)
(defn over-one? [x: int] -> bool (> x 1))
(defn twice [x: int] -> int (* x 2))
{definition}
(defn main []
  (let [xs ([]int [1 2 3])]
    (println (transduce {transform} + 0 xs))))
""", encoding="utf-8")
        run(compiler, "compile", main, "-o", out, fresh=True)
        generated.append(out.read_bytes())
    if len(set(generated)) != 1:
        raise RuntimeError("def, deftransform and inline comp generated different Odin")
    print("All three spellings generate identical Odin.")

    # Submit separate generations to a single session. Replacing the
    # definition must also affect subsequent local refinements.
    reduce_top = "(transduce top + 0 ([]int [1 2 3]))"
    forms = [
        "(def top (comp (map twice) (take 2)))",
        reduce_top,
        "(def top (comp (map twice) (take 1)))",
        reduce_top,
        "(let [local (comp top (map twice))] (transduce local + 0 ([]int [1 2 3])))",
        # Bring in the eager core overloads after resolving the one-argument
        # steps. Existing rule bindings must survive loading the library.
        "(let [page (->> ([]int [1 2 3 4]) (drop 1) (take 2))] (reduce + 0 page))",
        reduce_top,
        "(def page (comp (drop 1) (take 2)))",
        "(transduce page + 0 ([]int [1 2 3 4]))",
    ]
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=expr)) + "\n"
                       for i, expr in enumerate(forms))
    reply = run(compiler, "repl", main, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in reply.splitlines()]
    results = [event["text"].strip() for event in events if event["kind"] == "output"]
    done = [event["success"] for event in events if event["kind"] == "complete"]
    if results != ["6", "2", "4", "5", "2", "5"] or done != [True] * len(forms):
        raise RuntimeError(f"unexpected REPL results {results}, completions {done}")
    print("Live redefinition and local refinement agree across REPL generations.")

    main.write_text("""(package main)
(defn comp [x: int y: int] -> int (* x y))
(def answer (comp 6 7))
(defn main []
  (let [local (comp answer 2)]
    (println local)))
""", encoding="utf-8")
    if run(compiler, "run", main) != "84":
        raise RuntimeError("a user-defined comp lost its ordinary call semantics")
    print("Ordinary comp calls retain their meaning in def and let.")

    shutil.copytree(HERE / "billing", source / "billing")
    bills = source / "billing/billing.kvist"
    original = bills.read_text(encoding="utf-8")
    main.write_text("""(package main)
(import bill "billing")
;; The consumer's comp must not shadow comp inside billing.
(defn comp [x: int] -> int (* x 2))
(defn main []
  (let [xs ([]bill.Order [(bill.Order 1 0 false) (bill.Order 4 1 true) (bill.Order 8 2 true)])]
    (println (transduce bill.first-two + 0 xs))))
""", encoding="utf-8")
    timings = work / "timing.json"
    compile_args = (compiler, "compile", main, "--packages", "-o", out,
                    "--timings-json", timings)

    def check(expected):
        run(*compile_args)
        actual = run("odin", "run", out, "-file", "-warnings-as-errors")
        if actual != expected:
            raise RuntimeError(f"expected {expected} after edit, got {actual!r}")
        warm = out.read_bytes()
        run(*compile_args)
        if json.loads(timings.read_text(encoding="utf-8"))["cache_status"] != "hit":
            raise RuntimeError("unchanged package failed to hit its cache")
        if warm != out.read_bytes():
            raise RuntimeError("warm package changed the generated consumer")
        run(*compile_args, fresh=True)
        if warm != out.read_bytes():
            raise RuntimeError("cached and fresh consumers differ")

    check("9")
    # Preserve size and mtime so that only the changed contents distinguish
    # the two configurations. The consumer's own source stays untouched.
    stamp = bills.stat()
    bills.write_text(original.replace("(take 2)", "(take 1)"), encoding="utf-8")
    os.utime(bills, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
    check("3")
    bills.write_text(original.replace("(def first-two ", "(def- first-two "), encoding="utf-8")
    for fresh in (False, True):
        run(*compile_args, error="private or undefined: bill.first-two", fresh=fresh)
    bills.write_text(original, encoding="utf-8")
    check("9")
    print("Changed limits, private exports and restoration agree on warm and clean builds.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda name: Path(name).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-bindings-") as workdir:
        verify(args.compiler, Path(workdir).resolve())
