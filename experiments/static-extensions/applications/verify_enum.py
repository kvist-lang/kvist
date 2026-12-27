"""Check Vev's actual value-kind-rank with and without its trailing default."""

import argparse
import os
from pathlib import Path
import tempfile

from verify import ROOT, run, snapshot

# This is Vev's sort order, which differs from the enum's declaration order.
KINDS = "Nil Entity Int Float String Bool Keyword Symbol Uuid Instant Vector Map Set".split()


def verify(work, repos, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        run("odin", "build", ROOT / "src/cli/kvist", "-define:KVIST_EXPERIMENTAL_EXHAUSTIVE_CASE=true",
            "-out:" + str(compiler), cwd=ROOT, env=env)

    src = snapshot(repos, work, "vev") / "src"
    core = src / "vev/core.kvist"
    probe = src / "rank/main.kvist"
    probe.parent.mkdir()
    calls = " ".join(f"(vev.value-kind-rank .{kind})" for kind in KINDS)
    probe.write_text(f'(package main)\n(import vev "../vev")\n(defn main [] (println {calls}))\n', encoding="utf-8")
    original = core.read_text(encoding="utf-8")
    case = original.index("  (case kind\n", original.index("(defn value-kind-rank "))
    end = original.index("\n     99))", case)
    paired = original[:end] + original[end + len("\n     99"):]
    close = paired.index("])", paired.index("(defenum Value-Kind ["))
    extended = paired[:close] + "  Decimal" + paired[close:]
    line = original.count("\n", 0, case) + 1

    def ranks(label):
        p = run(compiler, "run", probe, cwd=work, env=env)
        values = list(map(int, p.stdout.split()))
        if values != list(range(len(KINDS))):
            raise RuntimeError(f"{label}: unexpected ranks {values}")
        print(f"{label}: {values}", flush=True)

    ranks("Original")
    try:
        core.write_text(paired, encoding="utf-8")
        ranks("Without default")
        core.write_text(extended, encoding="utf-8")
        p = run(compiler, "run", probe, cwd=work, env=env, status=1)
        if f"core.kvist:{line}:3: non-exhaustive case" not in p.stderr or "missing .Decimal" not in p.stderr:
            raise RuntimeError(p.stderr[-1500:])
        print(f"Adding .Decimal reported the missing variant at core.kvist:{line}:3.", flush=True)
        core.write_text(paired, encoding="utf-8")
        ranks("After removing Decimal")
    finally:
        core.write_text(original, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True, help="Directory containing the local Vev checkout")
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-vev-enum-") as temp:
        verify(Path(temp).resolve(), args.repos, args.compiler)
