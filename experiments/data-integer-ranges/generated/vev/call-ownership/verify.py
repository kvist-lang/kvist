"""Check the two ownership reports, with optional isolated Vev comparisons."""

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


def invoke(work, compiler, *, tests=0):
    generated = work.parent / (work.name + ".odin")
    command = (["test", "main.kvist", "--track-memory", "--generated", generated] if tests
               else ["compile", "main.kvist", "-o", generated])
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    result = subprocess.run([compiler, *command, "--ownership-audit"], cwd=work, env=env,
                            capture_output=True, text=True, timeout=300)
    log = result.stdout + result.stderr
    if result.returncode or any(s in log for s in ("+++ leak", "+++ bad free", "[WARN ")):
        raise RuntimeError(log[-3000:])
    if tests and ("Memory tracking is enabled" not in log or f"Finished {tests} tests" not in log):
        raise RuntimeError(log[-1500:])
    warnings = [line for line in log.splitlines() if "warning[KVO" in line]
    return warnings, generated.read_text()


def reduced(work, compiler):
    entry = work / "main.kvist"
    entry.write_text((HERE / "main.kvist").read_text())
    warnings, emitted = invoke(work, compiler, tests=3)
    expected = [
        ("KVO003", "item_text", False),
        ("KVO003", "datoms", False),
        ("KVO003", "empty.current", True),
        ("KVO003", "empty.aux", True),
        ("KVO008", "empty.current", True),
        ("KVO008", "empty.aux", True),
    ]

    def matches(entry):
        code, field, uncertain = entry
        return sum(f"warning[{code}/" in w and (", conservative]" in w) == uncertain and
                   (f"owned local {field} " in w or f"field `{field}`" in w) for w in warnings) == 1

    if (len(warnings) != len(expected) or not all(map(matches, expected)) or
            any(emitted.count(s) != 1 for s in (
                "append(&parts, item_text)", "append(&owned_parts, item_text)", "delete(part)",
                "delete(datoms)", "delete(empty.current)", "delete(empty.aux)"))):
        raise RuntimeError(warnings)
    print("Three tracked paths passed with six expected warnings.")
    entry.write_text(entry.read_text().replace("(delete datoms)", "(delete empty.datoms)"))
    moved, _ = invoke(work, compiler, tests=3)
    if [w for w in warnings if "owned local datoms " not in w] != moved:
        raise RuntimeError(moved)
    print("Deleting through the field instead of the old handle removed only the datoms warning.")
    entry.write_text((HERE / "invalid/main.kvist").read_text())
    warnings, _ = invoke(work, compiler)
    fields = [re.search(r"warning\[KVO003/use-after-ownership-transfer\]: owned local (\S+) ", w)
              for w in warnings]
    if not all(fields) or sorted(m[1] for m in fields) != ["empty.current", "item_text"]:
        raise RuntimeError(warnings)
    print("Both actual uses after release have definite KVO003. Neither was executed.")


def single_array(source):
    # Keep line numbers stable for the diagnostic comparison.
    start = source.index("(defn value-serializable-text ")
    end = source.index("(defn attr-serializable-text ", start)
    body = source[start:end]
    body = body.replace(" :defer\n            owned-parts (make [dynamic]string) :defer]", " :defer]\n")
    for argument in ("parts[0]", "parts[(- (count parts) 1)]", "item-text"):
        body = body.replace(f"(arr.push! owned-parts {argument})", "")
    body = body.replace("(for [part owned-parts]", "(for [part parts]")
    if "owned-parts" in body or body.count("(for [part parts]") != 3:
        raise RuntimeError("Vev serializer shape changed")
    return source[:start] + body + source[end:]


def pinned(work, compiler, repo):
    archive = subprocess.check_output(["git", "-C", repo, "archive", VEV, "src/vev"],
                                      env=dict(os.environ, GIT_NO_LAZY_FETCH="1"))
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=work, check=True)
    (work / "main.kvist").write_text((HERE / "vev/main.kvist").read_text())

    def upstream(tests):
        warnings, _ = invoke(work, compiler, tests=tests)
        return Counter(w.split("/src/vev/")[-1] for w in warnings if "/src/vev/" in w)

    def compare(after, expected):
        removed = before - after
        if after - before or Counter(line.split(": warning")[0] for line in removed.elements()) != expected:
            raise RuntimeError(f"Unexpected Vev change: {removed}, {after - before}")
        return removed

    before = upstream(4)
    serializer = work / "src/vev/edn_text.kvist"
    original = serializer.read_text()
    serializer.write_text(single_array(original))
    removed = compare(upstream(4), Counter(f"edn_text.kvist:{i}:36" for i in (2912, 2930, 2948)))
    if not all("warning[KVO003/use-after-ownership-transfer]: owned local item_text " in w for w in removed):
        raise RuntimeError(removed)
    print("Vev serialization with one array removed exactly three KVO003. Both runs passed four tests.")
    serializer.write_text(original)

    dispatch = work / "src/vev/query_dispatch.kvist"
    original = dispatch.read_text()
    if original.count("(delete empty-datoms)") != 1:
        raise RuntimeError("Vev DB cleanup shape changed")
    dispatch.write_text(original.replace("(delete empty-datoms)", "(delete empty.datoms)"))
    removed = compare(upstream(0), Counter({"query_dispatch.kvist:444:15": 1}))
    if "warning[KVO003/use-after-ownership-transfer]: owned local empty_datoms " not in next(iter(removed)):
        raise RuntimeError(removed)
    print("The same ownership change removed only KVO003 at Vev line 444. Compile only.")
    dispatch.write_text(original)

    # Diagnostic probe only. An empty DB changes lookup semantics.
    selector = work / "src/vev/query_resident_clause.kvist"
    source = selector.read_text()
    if source.count("(return db ") != 2:
        raise RuntimeError("Vev selector shape changed")
    selector.write_text(source.replace("(return db ", "(return (DB) "))
    expected = Counter(f"query_dispatch.kvist:{i}:15" for i in range(445, 451))
    expected["query_dispatch.kvist:443:48"] = 13
    removed = compare(upstream(0), expected)
    if (sum("warning[KVO008/" in w and "`empty." in w for w in removed) != 13 or
            sum("warning[KVO003/" in w and ", conservative]" in w for w in removed) != 6):
        raise RuntimeError(removed)
    print("Replacing two direct DB returns removed 13 KVO008 and six conservative KVO003. Compile only.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve(), required=True)
    parser.add_argument("--vev", type=Path, help="local Vev checkout with the pinned commit")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-calls-") as tmp:
        root = Path(tmp)
        (root / "reduced").mkdir()
        reduced(root / "reduced", args.compiler)
        if args.vev:
            (root / "app").mkdir()
            pinned(root / "app", args.compiler, args.vev.resolve())
