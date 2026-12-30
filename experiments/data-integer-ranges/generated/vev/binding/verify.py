"""Separate the last tuple buffer from the items owned by old candidates."""

import argparse
from collections import Counter
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
VEV = "2dce405cecddb41ad7b87f5dd9276ca31c97fc1e"

# The tracker names the allocation site, even when a later append grows items.
OLD_ITEMS = {
    "one_variable": ["clone_binding"],
    "two_variables": ["clone_binding", "binding_store_bang"],
    "conflicting_variable": ["clone_binding"],
}
ORIGINAL = {test: sites.copy() for test, sites in OLD_ITEMS.items()}
for name in ("empty_tuple", "one_variable", "two_variables"):
    ORIGINAL.setdefault(name, []).append("bind_input_pattern")


def run(work, compiler, label, expected):
    cmd = [compiler, "test", "main.kvist", "--ownership-audit", "--track-memory",
           "--generated", work / "generated.odin"]
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    result = subprocess.run(cmd, cwd=work, env=env, capture_output=True, text=True, timeout=300)
    log = result.stdout + result.stderr
    status = f"{len(expected)} tests failed." if expected else "All tests were successful."
    if (result.returncode != int(bool(expected)) or "Finished 5 tests in " not in log
            or status not in log or "Memory tracking is enabled" not in log
            or "+++ bad free" in log or "[WARN " in log):
        raise RuntimeError(f"{label}\n{log[-4000:]}")

    # The text after 'Finished' repeats failures in a summary.
    failures = re.findall(r"Memory failure in `tests\.(\w+)` with (\d+) leaks? and 0 bad frees",
                          log.split("Finished 5 tests in ")[0])
    sites = Counter(re.findall(r"\+\+\+ leak[^\n]*:v__(\w+)\(\)\]", log))
    if (sorted(failures) != sorted((test, str(len(origins))) for test, origins in expected.items())
            or sites != Counter(site for origins in expected.values() for site in origins)
            or log.count("+++ leak") != sum(sites.values())):
        raise RuntimeError(f"{label}\n{log[-4000:]}")

    warnings = Counter(line for line in log.splitlines() if "warning[KVO" in line)
    print(f"{label}: {sum(sites.values())} leaks, no bad frees, {sum(warnings.values())} warnings", flush=True)
    return warnings


def verify(work, compiler, repo):
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV, "src/vev"],
                                      env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, check=True)
    (work / "main.kvist").write_bytes((HERE / "main.kvist").read_bytes())
    path = work / "src/vev/query_input.kvist"
    source = path.read_text()
    before = run(work, compiler, "Original", ORIGINAL)

    # Preserve source line numbers so all unrelated diagnostics must match exactly.
    rows = source.splitlines(keepends=True)
    if rows[278].strip() != "(arr.push! out candidate))))" or rows[275].strip() != "(delete current)":
        raise ValueError("tuple loop changed")
    rows[278] = rows[278].replace("))))", ")) (delete current)))")
    path.write_text("".join(rows))
    outer = run(work, compiler, "Release final current", OLD_ITEMS)
    removed = list((before - outer).elements())
    if (outer - before or len(removed) != 1 or
            "query_input.kvist:268:22: warning[KVO002/unreleased-owned-local]: owned local current " not in removed[0]):
        raise RuntimeError(f"unexpected warning change: {removed}, {outer - before}")

    rows[275] = rows[275].replace("(delete current)", "(delete-bindings-shallow current)")
    path.write_text("".join(rows))
    both = run(work, compiler, "Also release superseded candidate items", {})
    if both != outer:
        raise RuntimeError(f"unexpected warning change: {outer - both}, {both - outer}")
    print("Only KVO002 at query_input.kvist:268:22 disappeared. All five corrected cases passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--vev", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-binding-") as directory:
        verify(Path(directory).resolve(), args.compiler.resolve(), args.vev.resolve())
