"""Verify generated public procedures with ordinary source macros and two consumers."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
GENERATOR = """(package generator)
(defmacro- render [target scale]
  (forms
    (quasiquote (defn- adjust [x: int] -> int (* x (unquote scale))))
    (quasiquote (defn  (unquote target) [x: int] -> int (adjust x)))))
(defmacro install [label scale]
  (let [target (symbol (str "apply-" (name label)))]
    (quasiquote (render (unquote target) (unquote scale)))))
"""
CLIENT = """(package main)
(import "left" :as l :refer [apply-rule])
(import r "right")
(defn main [] (println (l.forward 1) (apply-rule 2) (r.apply-rule 3) (l.total)))
"""


def verify(compiler, work):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, fresh=False, stdin=None, error=None):
        settings = dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env
        result = subprocess.run(args, cwd=ROOT, env=settings, input=stdin, text=True,
                                capture_output=True, timeout=120)
        if error is None and result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        if error is not None and (not result.returncode or error not in result.stderr):
            raise RuntimeError(f"expected {error!r}, got {result.stdout}{result.stderr}")
        return result.stdout.strip()

    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors", "-out:" + str(compiler))

    source = work / "source"
    for name in ("generator", "left", "right"):
        (source / name).mkdir(parents=True)
    generator = source / "generator/install.kvist"
    generator.write_text(GENERATOR, encoding="utf-8")
    for name, scale in (("left", 2), ("right", 4)):
        (source / name / "defs.kvist").write_text(
            f'(package {name})\n(import g "../generator")\n(g.install rule {scale})\n',
            encoding="utf-8")
    (source / "left/sibling.kvist").write_text(
        """(package left)
(def adjusted (map apply-rule))
(defn forward [x: int] -> int (apply-rule x))
(defn total [] -> int (transduce adjusted + 0 ([]int [1 2])))
""", encoding="utf-8")
    main = source / "main.kvist"
    main.write_text(CLIENT, encoding="utf-8")
    out, timings = work / "main.odin", work / "timings.json"
    command = (compiler, "compile", main, "--packages", "-o", out, "--timings-json", timings)

    def check(expected):
        # Execute the linked output. Checking the root file alone would
        # miss an old implementation retained in an imported package.
        for mode in ("changed", "warm", "clean"):
            run(*command, fresh=mode == "clean")
            if mode == "warm" and json.loads(timings.read_text())["cache_status"] != "hit":
                raise RuntimeError("expected the unchanged build to hit its cache")
            actual = run("odin", "run", out, "-file", "-warnings-as-errors")
            if actual != expected:
                raise RuntimeError(f"{mode} expected {expected!r}, got {actual!r}")

    def replace_generator(text):
        # Keep file size, mtime, package paths and every caller unchanged.
        stat = generator.stat()
        if len(text.encode()) != stat.st_size:
            raise ValueError("fixture edit changed generator size")
        generator.write_text(text, encoding="utf-8")
        os.utime(generator, ns=(stat.st_atime_ns, stat.st_mtime_ns))

    check("2 4 12 6")
    replace_generator(GENERATOR.replace("(* x ", "(+ x "))
    check("3 4 7 7")
    if run(compiler, "eval", main, "(l.apply-rule 5)") != "7":
        raise RuntimeError("eval missed the edited generator")
    requests = "".join(json.dumps(dict(id=str(i), op="eval", source=form)) + "\n"
                       for i, form in enumerate(("(apply-rule 5)", "(r.apply-rule 5)")))
    reply = run(compiler, "repl", main, "--protocol", "jsonl", stdin=requests)
    events = [json.loads(line) for line in reply.splitlines()]
    values = [e["text"].strip() for e in events if e["kind"] == "output"]
    done = [e["success"] for e in events if e["kind"] == "complete"]
    if values != ["7", "9"] or done != [True, True]:
        raise RuntimeError(f"unexpected REPL results {values}, completions {done}")

    replace_generator(GENERATOR.replace("defn  ", "defn- "))
    for fresh in (False, True):
        run(*command, fresh=fresh, error="private or undefined: l.apply-rule")
    replace_generator(GENERATOR)
    check("2 4 12 6")
    print("Generated exports, helper isolation, same-size edits, privacy, eval and REPL passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda name: Path(name).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-generated-exports-") as workdir:
        verify(args.compiler, Path(workdir).resolve())
