"""Check a field replacement and a consume-only counterpart without running the latter."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]


def check(work, compiler, require_clean):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    source = (HERE / "main.kvist").read_text()
    generated = work / "generated"
    generated.mkdir()

    def invoke(*args):
        p = subprocess.run([compiler, *args, "--ownership-audit"], cwd=work, env=env,
                           capture_output=True, text=True, timeout=120)
        log = p.stdout + p.stderr
        if p.returncode or "+++ leak" in log or "[WARN " in log:
            raise RuntimeError(log)
        return [line for line in log.splitlines() if "warning[KVO" in line]

    for variant, text in (
        ("explicit", source),
        ("automatic", source.replace("(release column)", "")),
        ("consumed", source.replace("(set! column^.items (make [dynamic]int 2))", "")),
    ):
        if variant != "explicit" and text == source:
            raise RuntimeError(f"missing {variant} edit")
        path = work / f"{variant}.kvist"
        path.write_text(text)
        warnings = invoke("compile", path, "-o", generated / f"{variant}.odin")
        if any("warning[KVO003/" not in w or "column.items" not in w for w in warnings):
            raise RuntimeError("\n".join(warnings))
        if variant == "consumed":
            if not warnings:
                raise RuntimeError("missing use after transfer on consumed field")
            print("consumed: KVO003, compile only")
            continue
        if require_clean and warnings:
            raise RuntimeError("\n".join(warnings))
        if variant == "automatic" and warnings:
            print("automatic: KVO003, cleanup unproven, compile only")
            continue
        test_warnings = invoke("test", path, "--track-memory")
        if len(test_warnings) != len(warnings):
            raise RuntimeError(f"{variant}: compile and test warnings disagree")
        print(f"{variant}: {len(warnings)} KVO003, passed with memory tracking")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve(), required=True)
    parser.add_argument("--require-clean", action="store_true",
                        help="require both replacement cases to pass without warnings")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-replacement-") as work:
        check(Path(work).resolve(), args.compiler, args.require_clean)
