"""Measure peak memory of a fixed 512-field derivation on macOS."""

import argparse
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]


def program(levels):
    forms = ["(package main)", "(defn w0 [s: string] -> string s)"]
    for i in range(1, levels + 1):
        forms.append(f"(defn w{i} [s: string] -> string (w{i-1} (w{i-1} s)))")
    fields = " ".join(f"v{i}: int" for i in range(512))
    forms.extend([
        f"(defstruct Record [{fields}])",
        f"(defmacro- key [row] (symbol (build-call w{levels} (name (first row)))))",
        "(defmacro measure [T f] (let [keys (map key (struct-fields T))] "
        "(quasiquote (defn (unquote f) [] -> int (unquote (count keys))))))",
        "(derive measure Record size)",
    ])
    return "\n".join(forms) + "\n"


def measure(compiler, work):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_NO_COMPILE_CACHE="1",
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    source = work / "main.kvist"
    for levels in (1, 10):
        source.write_text(program(levels), encoding="utf-8")
        output = subprocess.check_output([compiler, "macroexpand", source, "(derive measure Record check)"],
                                         cwd=work, env=env, text=True, timeout=60)
        if output.strip() != "(defn check [] -> int 512)":
            raise RuntimeError(output)
        samples = []
        for _ in range(3):
            result = subprocess.run(["/usr/bin/time", "-l", compiler, "frontend-check", source],
                                    cwd=work, env=env, capture_output=True, text=True, timeout=60, check=True)
            match = re.search(r"(\d+)\s+peak memory footprint", result.stderr)
            if not match:
                raise RuntimeError(result.stderr)
            samples.append(int(match[1]))
        print(f"{compiler.name} w{levels} median {statistics.median(samples):,} bytes, samples {samples}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path, nargs="+")
    with tempfile.TemporaryDirectory(prefix="kvist-helper-bench-") as folder:
        for path in parser.parse_args().compiler:
            measure(path.resolve(), Path(folder).resolve())
