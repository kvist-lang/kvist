"""Check both lookup exits and ensure escaping aliases stay visible to the audit."""

import argparse
import csv
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
LIBRARY = HERE.parents[1] / "src/kvist"


def check_lifetimes(compiler, env, baseline):
    report = subprocess.run([compiler, "lifetimes", "main.kvist", "--locals"], cwd=HERE, env=env,
                            capture_output=True, check=True, text=True, timeout=120)
    rows = csv.DictReader(report.stdout.splitlines(), delimiter="\t")
    deletes = [(row["local"], row["detail"]) for row in rows if row["kind"] == "delete"]
    expected_deletes = [(f"{name}.index", f"{name}.index") for name in ("direct", "projected")]
    if baseline:
        expected_deletes.extend([("direct.index", "direct"), ("projected.index", "projected")])
    if sorted(deletes) != sorted(expected_deletes):
        raise RuntimeError(f"Unexpected releases in local lifetime report: {deletes}")


def automatic_reader(work):
    auto = work / "automatic.kvist"
    source = (HERE / "main.kvist").read_text()
    for owner in ("direct", "projected"):
        cleanup = f"(delete {owner}.index)"
        if source.count(cleanup) != 1:
            raise RuntimeError(f"Expected exactly one {cleanup} in the reader")
        source = source.replace(cleanup, "")
    auto.write_text(source)
    return auto


def check_warnings(log, expected):
    warnings = [line for line in log.splitlines() if "warning[KVO" in line]
    for code, field, conservative in expected:
        matches = [w for w in warnings if f"warning[{code}/" in w and
                   (", conservative]" in w) == conservative and
                   (f"owned local {field} " in w or f"field `{field}`" in w)]
        if len(matches) != 1:
            raise RuntimeError(f"Expected one {code} for {field}. Got {warnings}")
    if len(warnings) != len(expected):
        raise RuntimeError(warnings)


def verify(compiler, work, baseline=False):
    env = dict(os.environ, KVIST_ROOT=str(LIBRARY), KVIST_CACHE_DIR=str(work / "cache"))
    check_lifetimes(compiler, env, baseline)
    auto = automatic_reader(work)
    outputs = {}
    for case in ("reader", "controls", "automatic"):
        output = work / (case + ".odin")
        if case == "controls":
            args = ["compile", "invalid/main.kvist", "-o", output]
            expected = [("KVO003", f"{name}.index", False)
                        for name in ("removed", "stored", "relayed", "passed")]
        else:
            entry = auto if case == "automatic" else "main.kvist"
            args = ["test", entry, "--track-memory", "--generated", output]
            expected = []
            if baseline:
                expected.append(("KVO008", "projected.index", True))
                if case == "reader":
                    expected.extend([("KVO003", "direct.index", False),
                                     ("KVO003", "projected.index", True)])
        result = subprocess.run([compiler, *args, "--ownership-audit"], cwd=HERE, env=env,
                                capture_output=True, text=True, timeout=120)
        log = result.stdout + result.stderr
        leaks = baseline and case == "automatic"
        if result.returncode != int(leaks) or "+++ bad free" in log or "[WARN " in log:
            raise RuntimeError(log)
        if case != "controls" and ("Memory tracking is enabled" not in log or "Finished 2 tests " not in log):
            raise RuntimeError(log)
        if log.count("+++ leak") != (4 if leaks else 0):
            raise RuntimeError(log)
        if leaks:
            for name in ("found", "missing"):
                if f"Memory failure in `tests.{name}` with 2 leaks and 0 bad frees" not in log:
                    raise RuntimeError(log)
        check_warnings(log, expected)
        if case == "automatic":
            generated = output.read_text()
            for owner in ("direct", "projected"):
                if generated.count(f"defer delete({owner}.index)") != int(not baseline):
                    raise RuntimeError(f"Unexpected automatic cleanup for {owner}.index")
        else:
            outputs[case] = output.read_bytes()
        label = "baseline" if baseline else "candidate"
        status = "compile only" if case == "controls" else f"{log.count('+++ leak')} leaks"
        print(f"{label} {case}: {len(expected)} warning(s), {status}")
    return outputs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, help="Kvist at 01def979")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-returned-aliases-") as tmp:
        root = Path(tmp)
        candidate = verify(args.compiler.resolve(), root)
        if args.baseline:
            original = root / "baseline"
            original.mkdir()
            if verify(args.baseline.resolve(), original, baseline=True) != candidate:
                raise RuntimeError("Generated Odin changed in the reader or the controls")
            print("Both compilers emitted identical Odin for the explicit reader and controls.")


if __name__ == "__main__":
    main()
