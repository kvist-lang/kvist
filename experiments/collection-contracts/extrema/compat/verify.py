"""Check the public ranking APIs and measure generated source for isolated users."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent


def program(package, ranking):
    if package == "arr":
        values, score, output = "xs ([]int [7 0 3])", "(fn [x: int] -> i64 (i64 x))", "best"
    else:
        values, score, output = "xs: Data [7 0 3]", "p.int", "(p.int best)"
    body = "(println (p.count xs))"
    if ranking:
        body = f"(let [[best ok] (p.min-by {score} xs)] (println {output} ok))"
    return f'(package main)\n(import p "kvist:{package}")\n(defn main [] (let [{values}] {body}))\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--library", type=Path, default=HERE.parents[3] / "src/kvist")
    parser.add_argument("--public-only", action="store_true", help="compare versions predating coll.max-by")
    args = parser.parse_args()
    cli = args.compiler.resolve()
    with tempfile.TemporaryDirectory(prefix="kvist-extrema-") as tmp:
        root = Path(tmp).resolve()
        env = dict(os.environ, KVIST_ROOT=str(args.library.resolve()), KVIST_CACHE_DIR=str(root / "cache"),
                   TMPDIR=str(root), PWD=str(root))

        def run(*command):
            result = subprocess.run(command, env=env, cwd=root, capture_output=True, text=True)
            log = result.stdout + result.stderr
            if result.returncode or "warning[" in log:
                raise RuntimeError((command, log))
            return log

        for package in ("arr", "data"):
            for ranking in (False, True):
                (root / "main.kvist").write_text(program(package, ranking))
                run(cli, "compile", "main.kvist", "--ownership-audit", "-o", "out.odin")
                source = (root / "out.odin").read_bytes()
                if package == "arr" and (b"kvist_data_" in source or b"Data :: struct" in source):
                    raise AssertionError("native program includes the Data runtime")
                result = run("odin", "run", "out.odin", "-file", "-warnings-as-errors", "-out:out").strip()
                if result != ("0 true" if ranking else "3"):
                    raise AssertionError(result)
                print(package, "min-by" if ranking else "count", len(source), "bytes")

        suites = ["public"] if args.public_only else ["public", "coll"]
        for suite in suites:
            path = HERE / "main.kvist" if suite == "public" else HERE / "coll/main.kvist"
            generated = root / f"{suite}.odin"
            for mode, command in (
                ("debug", [cli, "test", path, "--track-memory", "--ownership-audit",
                           "--generated", generated]),
                ("speed", ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                           "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                           "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:tests"]),
            ):
                log = run(*command)
                if "Memory tracking is enabled" not in log or "successful." not in log:
                    raise AssertionError(log)
                print(suite, mode, next(line for line in log.splitlines() if line.startswith("Finished ")))


if __name__ == "__main__":
    main()
