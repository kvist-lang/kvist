"""Run both hygiene modes against the same package, REPL session and compilation cache."""

import argparse
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, repos):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    source = HERE / "migration/main.kvist"

    def run(*args, stdin=None):
        result = subprocess.run(args, cwd=ROOT, env=env, capture_output=True,
                                input=stdin, text=True, timeout=240)
        if result.returncode:
            raise RuntimeError(f"{args}: {result.stderr[-1600:]}")
        return result.stdout.strip()

    default, hygiene = work / "default", work / "hygiene"
    for cli in (default, hygiene):
        flags = ["-define:KVIST_EXPERIMENTAL_HYGIENE=true"] if cli == hygiene else []
        run("odin", "build", "src/cli/kvist", "-out:" + str(cli), *flags)
        binding = "lib__helper" if cli == hygiene else "helper"
        expected = {"(lib.invoke 1)": f"({binding} 1)", "(lib.local 1)": "(lib__helper 1)",
                    "(lib.caller 1)": "(helper 1)", "(literal)": '"abc#"'}
        for form, expansion in expected.items():
            output = run(cli, "macroexpand", source, form)
            if output != expansion:
                raise RuntimeError(f"Unexpected expansion of {form}: {output}")
        # A retained definition calls a sibling macro. Inspecting a private
        # member must fail without affecting the next expansion.
        requests = [("eval", "(defmacro label [] `(literal))"), ("macroexpand", "(lib.helper 1)"),
                    ("macroexpand", "(label)"), ("macroexpand", "(lib.invoke 1)")]
        stdin = "".join(json.dumps(dict(id=str(i), op=op, source=form)) + "\n"
                        for i, (op, form) in enumerate(requests))
        events = [json.loads(line) for line in run(cli, "repl", source, "--protocol", "jsonl",
                                                    stdin=stdin).splitlines()]
        done = [e["success"] for e in events if e["kind"] == "complete"]
        text = [e["text"].strip() for e in events if e["kind"] == "expansion"]
        if done != [True, False, True, True] or text != [expected["(literal)"], expected["(lib.invoke 1)"]]:
            raise RuntimeError(f"REPL and command disagreed: {events}")
    for cli in (default, hygiene, default):
        output = run(cli, "run", source)
        pattern = r"11 11 101 abc# __kvist_auto_\d+_abc" if cli == hygiene else "101 11 101 abc# abc#"
        if not re.fullmatch(pattern, output):
            raise RuntimeError(f"Unexpected {cli.name} output: {output}")
        print(cli.name, output, flush=True)
    if repos:
        compare = runpy.run_path(str(HERE.parent / "compare_applications.py"))["compare_applications"]
        compare(repos, work, env, default, hygiene)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, help="Local projects directory for Kimen, Vev, Ro and temporal-sdk-odin")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-hygiene-") as temp:
        verify(Path(temp).resolve(), args.repos)
