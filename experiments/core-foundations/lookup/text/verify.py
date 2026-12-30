"""Try a restricted associated string result in a temporary build. Never run the unsafe clients."""

import argparse
import csv
from dataclasses import dataclass
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
MODEL = (HERE / "model/model.kvist").read_text()
SOURCE = "(return a hit)"
PROJECTION = "(return key.left hit)"


def run(cwd, env, *args, reject=None):
    result = subprocess.run(args, cwd=cwd, env=env, text=True, capture_output=True, timeout=180)
    log = result.stdout + result.stderr
    if reject:
        if result.returncode <= 0 or reject not in result.stderr:
            raise AssertionError((args, reject, log[-2000:]))
    elif result.returncode or any(mark in log for mark in ("+++ leak", "+++ bad free", "[WARN ")):
        raise RuntimeError((args, log[-2000:]))
    return log


def invalid(cli, work, env):
    source = work / "negative.kvist"
    for body in (
        '(return (strings.clone a) hit)',
        '(return (if hit a (strings.clone b)) hit)',
        '(return (strings.trim-space a) hit)',
        '(set! a b) (return a hit)',
    ):
        app = MODEL.replace(SOURCE, body)
        if "strings." in body:
            app = app.replace("(package model)", '(package model)\n(import strings "core:strings")')
        source.write_text(app)
        run(work, env, cli, "compile", source, "-o", "negative.odin",
            reject="invalid implementation read_title of read-field: associated text needs")
    for body in (
        "(return (if hit key.left key.right) hit)",
        "(return (if hit key.left a) hit)",
        "(set! key.left b) (return key.left hit)",
        "(let [copy key] (set! copy.left b) (return copy.left hit))",
    ):
        source.write_text(MODEL.replace(PROJECTION, body))
        run(work, env, cli, "compile", source, "-o", "mixed.odin",
            reject="invalid implementation read_caption of read-field: associated text needs")
    source.write_text(MODEL.replace(SOURCE, '(return "fixed" hit)'))
    run(work, env, cli, "compile", source, "-o", "fixed.odin")
    print("Literal accepted. Owned, mixed, unknown, reassigned and ambiguous field origins rejected.")


@dataclass(frozen=True)
class Probe:
    name: str
    deleted: str
    shape: str

    def sources(self, field):
        if self.name.endswith(("-swapped", "-rebuilt")):
            return {"right" if field == "left" else "left"}
        if self.name.endswith("-fallback"):
            return {field, "right"}
        return {field}


def expressions(shape):
    if shape == "bound":
        yield "field", "swapped", "v (m.swapped key)"
        yield "field", "rebuilt", "v (m.rebuilt key.left key.right)"
        yield "field", "alias", "v (m.via-alias key)"
        yield "field", "fallback", "v (m.via-fallback key)"
    projected = shape != "title"
    key = "(m.Caption left right)" if shape == "inline" else "key"
    a = '""' if projected else "s"
    concrete = "ordinary-caption" if projected else "concrete"
    named = "named-caption" if projected else "named"
    for method, wrapper, forward in (("ordinary", concrete, concrete), ("field", "relay", named)):
        call = f'(m.read-{method} {key} {a} "b" true)'
        yield method, "tuple", f"[v found] {call}"
        yield method, "try", f"v (try {call})"
        yield method, "optional", f'v (or-else {call} "")'
        yield method, "wrapper", f'v (m.{wrapper} {key} {a} "b" true "")'
        yield method, "named", f'v (m.{forward} :b "b" :a {a} :hit true :key {key} :fallback "")'
        if not projected:
            yield method, "miss", f'v (m.{wrapper} key "a" "b" false s)'


def probes(client, fields):
    source = ['(package main)', '(import m "./model")', '(import strings "core:strings")']
    lines = {}
    shapes = ("bound", "inline") if fields else ("title",)
    owners = ("left", "right") if fields else ("s",)
    for shape in shapes:
        for method, case, expr in expressions(shape):
            for owner in owners:
                fn = f"{method}-{shape}-{owner}-{case}"
                source.append(f'(defn {fn} [] -> [size: int ok: bool]')
                if fields:
                    source.append('  (let [left (strings.clone "L") right (strings.clone "R")')
                    if shape == "bound":
                        source.append('        key (m.Caption left right)')
                else:
                    source.append('  (let [key (m.Title 9) s (strings.clone "abc")')
                source += [f'        {expr}]', f'    (delete {owner})', '    (return (len v) true)))']
                lines[len(source)] = Probe(fn, owner, shape)
    source.append("(defn main [] (println 0))")
    client.write_text("\n".join(source) + "\n")
    return lines


def inspect(cli, app, env, probes, expected, param, field):
    def rows(path, flag):
        log = run(app, env, cli, "lifetimes", path, flag)
        return list(csv.DictReader(log.splitlines(), delimiter="\t"))

    calls = rows("model/model.kvist", "--calls")
    actual = {(r["call"], r["declaration"], r["detail"]) for r in calls if r["kind"] == "borrow"}
    details = {
        "read-title": f"result v borrows argument {2 if param == 'a' else 3} ({param})",
        "read-caption": f"result v borrows argument 1 (key) field {field}",
    }
    if actual != {(op, name, d) for op in ("read-field", "read-ordinary") for name, d in details.items()}:
        raise AssertionError(actual)

    # A bound field is a place in the record. An inline field refers directly
    # to its initializer. Check every probe, even when the other owner is deleted.
    origins = set()
    for row in rows("main.kvist", "--locals"):
        if row["local"] == "v" and row["kind"] in ("copy", "borrow"):
            match = re.search(r"\b([\w.]+) at ", row["detail"])
            if match:
                origins.add((row["declaration"], row["kind"], match[1]))
    wanted = set()
    for probe in probes:
        if probe.shape == "bound":
            wanted.update((probe.name, "copy", "key." + f) for f in probe.sources(field))
        elif probe.shape == "inline":
            wanted.add((probe.name, "borrow", field))
        elif probe.name in expected:
            wanted.add((probe.name, "borrow", "s"))
    if origins != wanted:
        raise AssertionError(("wrong origins", origins - wanted, "missing", wanted - origins))


def audit(cli, work, env, fields):
    app = work / ("captions" if fields else "titles")
    model = app / "model/model.kvist"
    model.parent.mkdir(parents=True)
    lines = probes(app / "main.kvist", fields)
    bound_count = sum(p.shape == "bound" for p in lines.values())
    output = work / "probe.odin"
    stamp = None
    for variant, cache in zip("aabba", ["miss", "hit", "miss", "hit", "hit"]):
        field = "right" if fields and variant == "b" else "left"
        param = "a" if fields else variant
        # Pad left by one byte so the editor can swap sides without changing size.
        body = MODEL.replace(SOURCE, f"(return {param} hit)").replace(PROJECTION, f"(return key.{field:5} hit)")
        model.write_text(body)
        stamp = stamp or model.stat()
        if model.stat().st_size != stamp.st_size:
            raise AssertionError("Adapter edits must preserve file size")
        os.utime(model, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        if fields:
            expected = {p.name for p in lines.values() if p.deleted in p.sources(field)}
        else:
            expected = {p.name for p in lines.values() if param == "a" or p.name.endswith("-miss")}
        wanted = {(line, 18, "KVO005") for line, p in lines.items() if p.name in expected}
        # Bound keys own both strings. Inline reader arguments only borrow them.
        wanted.update((line - 1, 13, "KVO003") for line, p in lines.items() if p.shape == "bound")
        for mode, args in (
            ("flat", ["compile", "main.kvist", "-o", output]),
            ("packages", ["check", "main.kvist", "--generated", output, "--explain-cache"]),
        ):
            log = run(app, env, cli, *args, "--ownership-audit")
            if mode == "packages" and f"cache: {cache}:" not in log:
                raise AssertionError((cache, log[:900]))
            warnings = re.findall(r"main\.kvist:(\d+):(\d+): warning\[(KVO\d+)/", log)
            actual = {(int(line), int(col), code) for line, col, code in warnings}
            if len(wanted) != log.count("warning[") or actual != wanted:
                raise AssertionError((mode, field, param, "extra", actual - wanted, "missing", wanted - actual))
            generated = output.read_text()
            if "delete(v)" in generated:
                raise AssertionError("Generated cleanup for a borrowed value")
            for side in ("left", "right"):
                if generated.count(f"defer delete(key.{side})") != bound_count:
                    raise AssertionError((mode, side, "incorrect field cleanup"))
        inspect(cli, app, env, lines.values(), expected, param, field)
        print(f"Adapter returns {field if fields else param}, package cache {cache}, {len(expected)} KVO005 per mode")


def tracked_tests(cli, work, env):
    app = work / "safe"
    model = app / "model/model.kvist"
    model.parent.mkdir(parents=True)
    for field in ("left", "right"):
        model.write_text(MODEL.replace(PROJECTION, f"(return key.{field} hit)"))
        source = (HERE / "main.kvist").read_text().replace("raw-data key.left", f"raw-data key.{field}")
        (app / "main.kvist").write_text(source.replace("raw-data left", f"raw-data {field}"))
        tracked = run(app, env, cli, "test", "main.kvist", "--track-memory", "--ownership-audit")
        if ("Finished 4 tests in " not in tracked or "Memory tracking is enabled" not in tracked
                or "warning[" in tracked):
            raise AssertionError(tracked)
        print(f"Four tracked tests passed for key.{field} with no warnings. Reads allocate nothing.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, help="unmodified Kvist for the rejection control")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="assoc-text-") as tmp:
        work = Path(tmp).resolve()
        shutil.copytree(ROOT / "src", work / "src")
        env = dict(os.environ, KVIST_ROOT=str(work / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"),
                   TMPDIR=str(work))
        for key in ("KVIST_NO_COMPILE_CACHE", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
            env.pop(key, None)
        original = args.compiler.resolve() if args.compiler else work / "standard"
        build = ["odin", "build", "src/cli/kvist", "-warnings-as-errors", "-thread-count:3"]
        if not args.compiler:
            run(work, env, *build, f"-out:{original}")
        run(work, env, original, "compile", HERE / "model/model.kvist", "-o", "standard.odin",
            reject="must be a concrete plain value, got string")
        run(work, env, "git", "apply", HERE / "reader.patch")
        cli = work / "trial"
        run(work, env, *build, "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", f"-out:{cli}")
        invalid(cli, work, env)
        audit(cli, work, env, fields=False)
        audit(cli, work, env, fields=True)
        tracked_tests(cli, work, env)


if __name__ == "__main__":
    main()
