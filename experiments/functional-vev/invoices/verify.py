"""Compare the original Vev invoice transducer with the library's keyed fold."""

from pathlib import Path
import re
import subprocess
import sys


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from transactions.verify import snapshot


VEV = "3d8eacf1ef45271fbdd120c8e1c49e05cd9495ed"
TRIALS = Path("experiments/functional/api-trials")
SUITE = TRIALS / "collections/main.kvist"


def once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected one occurrence of {old!r} in the pinned source")
    return source.replace(old, new)


def measure_offers(work):
    selection = work / TRIALS / "named/selection.kvist"
    code = once(selection.read_text(), "link: coredb.Links])", "link: coredb.Links offers: ^int])")
    code = once(code, "(Incoming targets (coredb.Links key))", "(Incoming targets (coredb.Links key) nil)")
    offer = "(let [[next done] (step acc (coredb.entity db id))]"
    code = once(code, offer, "(when (!= rows.offers nil) (inc! rows.offers^))\n              " + offer)
    selection.write_text(code)
    suite = work / SUITE
    tests = once(suite.read_text(), "(package tests)", '(package tests)\n(import mem "core:mem")')
    suite.write_text(tests + "\n" + (HERE / "measure.kvist.in").read_text())


def check(work, compiler, env, label, count):
    generated = work / "invoices.odin"
    commands = {
        "debug": [compiler, "test", SUITE, "--ownership-audit", "--track-memory", "--generated", generated],
        "optimized": ["odin", "test", generated, "-file", "-o:speed", "-warnings-as-errors",
                      "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
                      "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / 'invoices'}"],
    }
    samples = {}
    for build, command in commands.items():
        result = subprocess.run(command, cwd=work, env=env, capture_output=True, text=True, timeout=180)
        log = result.stdout + result.stderr
        if (result.returncode or f"Finished {count} tests in " not in log
                or "All tests were successful" not in log or "Memory tracking is enabled" not in log
                or any(s in log for s in ("warning[", "[WARN ", "+++ leak", "+++ bad free"))):
            raise RuntimeError(f"{label} {build} failed\n{log[:4000]}")
        print(f"{label} {build} passed {count} tracked tests")
        if count == 10:
            rows = re.findall(r"^invoice (\d+) (\d+) (\d+)$", log, re.M)
            if sorted(row[0] for row in rows) != ["6", "7"]:
                raise RuntimeError(f"Missing invoice measurements\n{log[:4000]}")
            for visits, allocations, peak in rows:
                samples[build, visits] = (int(allocations), int(peak))
                print(f"  offers={visits} allocations={allocations} peak_bytes={peak}")
    return samples


def main():
    with snapshot(VEV, __doc__) as (work, compiler, env):
        report = work / TRIALS / "invoices/report.kvist"
        original = report.read_text()
        prefix = original[:original.index("(defn- add! ")]
        prefix = once(prefix, "(package invoices)", '(package invoices)\n(import coll "kvist:coll")')
        keyed = prefix + (HERE / "summarize.kvist.in").read_text()

        check(work, compiler, env, "Original", 9)
        report.write_text(keyed)
        check(work, compiler, env, "Keyed", 9)

        measure_offers(work)
        trial = check(work, compiler, env, "Measured keyed", 10)
        report.write_text(original)
        baseline = check(work, compiler, env, "Measured original", 10)
        for key, expected in baseline.items():
            if not all(expected) or not all(trial[key]) or any(a > b for a, b in zip(trial[key], expected)):
                raise AssertionError((key, "original", expected, "keyed", trial[key]))


if __name__ == "__main__":
    main()
