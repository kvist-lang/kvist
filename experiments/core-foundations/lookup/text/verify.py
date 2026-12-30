"""Try a restricted associated string result in a temporary build. Never run the unsafe clients."""

import argparse
import csv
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
        '(return key.text hit)',
    ):
        app = MODEL.replace(SOURCE, body)
        if "strings." in body:
            app = app.replace("(package model)", '(package model)\n(import strings "core:strings")')
        if "key.text" in body:
            app = app.replace("Title [id: int]", "Title [text: string]")
        source.write_text(app)
        run(work, env, cli, "compile", source, "-o", "negative.odin",
            reject="invalid implementation read_title of read-field: associated text needs")
    source.write_text(MODEL.replace(SOURCE, '(return "fixed" hit)'))
    run(work, env, cli, "compile", source, "-o", "fixed.odin")
    print("Literal accepted. Owned, mixed, unknown, reassigned and projected storage rejected.")


def probes(client):
    source = ['(package main)', '(import m "./model")', '(import strings "core:strings")']
    lines = {}
    for method, wrapper, named in (("read-ordinary", "concrete", "concrete"),
                                    ("read-field", "relay", "named")):
        for case, expr in (
            ("tuple", f'[v found] (m.{method} key s "b" true)'),
            ("try", f'v (try (m.{method} key s "b" true))'),
            ("optional", f'v (or-else (m.{method} key s "b" true) "")'),
            ("wrapper", f'v (m.{wrapper} key s "b" true "")'),
            ("named", f'v (m.{named} :b "b" :a s :hit true :key key :fallback "")'),
            ("miss", f'v (m.{wrapper} key "a" "b" false s)'),
        ):
            fn = f"{wrapper}-{case}"
            source += [f'(defn {fn} [] -> [size: int ok: bool]',
                       '  (let [key (m.Title 9) s (strings.clone "abc")',
                       f'        {expr}]', '    (delete s)', '    (return (len v) true)))']
            lines[len(source)] = fn
    source.append("(defn main [] (println 0))")
    client.write_text("\n".join(source) + "\n")
    return lines


def inspect(cli, app, env, expected, owner):
    def rows(path, flag):
        log = run(app, env, cli, "lifetimes", path, flag)
        return list(csv.DictReader(log.splitlines(), delimiter="\t"))

    calls = rows("model/model.kvist", "--calls")
    actual = {r["call"]: r["detail"] for r in calls if r["kind"] == "borrow"}
    index = 2 if owner == "a" else 3
    detail = f"result v borrows argument {index} ({owner})"
    if actual != {"read-field": detail, "read-ordinary": detail}:
        raise AssertionError(actual)
    locals_ = rows("main.kvist", "--locals")
    origins = {r["declaration"] for r in locals_ if r["kind"] == "borrow" and
               r["local"] == "v" and re.search(r"\bs at ", r["detail"])}
    if origins != expected:
        raise AssertionError((expected, origins, [r for r in locals_ if r["kind"] == "borrow"][:4]))


def audit(cli, work, env):
    app = work / "audit"
    model = app / "model/model.kvist"
    model.parent.mkdir(parents=True)
    lines = probes(app / "main.kvist")
    output = work / "probe.odin"
    stamp = None
    for owner, cache in zip("aabba", ["miss", "hit", "miss", "hit", "hit"]):
        model.write_text(MODEL.replace(SOURCE, f"(return {owner} hit)"))
        stamp = stamp or model.stat()
        os.utime(model, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        expected = {fn for fn in lines.values() if owner == "a" or fn.endswith("-miss")}
        for mode, args in (
            ("flat", ["compile", "main.kvist", "-o", output]),
            ("packages", ["check", "main.kvist", "--generated", output, "--explain-cache"]),
        ):
            log = run(app, env, cli, *args, "--ownership-audit")
            if mode == "packages" and f"cache: {cache}:" not in log:
                raise AssertionError((cache, log[:900]))
            warnings = re.findall(r"main\.kvist:(\d+):18: warning\[KVO005/", log)
            if len(warnings) != log.count("warning[") or len(warnings) != len(expected) or {
                lines[int(line)] for line in warnings
            } != expected:
                raise AssertionError((mode, owner, expected, log[-2000:]))
            if "delete(v)" in output.read_text():
                raise AssertionError("Generated cleanup for a borrowed value")
        inspect(cli, app, env, expected, owner)
        print(f"Adapter returns {owner}, package cache {cache}, {len(expected)} warnings per mode")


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
        audit(cli, work, env)
        tracked = run(work, env, cli, "test", HERE / "main.kvist", "--track-memory", "--ownership-audit")
        if ("Finished 2 tests in " not in tracked or "Memory tracking is enabled" not in tracked
                or "warning[" in tracked):
            raise AssertionError(tracked)
        print("Two tracked tests passed with no warnings. Reads allocate nothing.")


if __name__ == "__main__":
    main()
