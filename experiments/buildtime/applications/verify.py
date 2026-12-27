"""Exercise existing policy functions in isolated, pinned source snapshots."""

import argparse
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
FLAGS = ("-define:KVIST_EXPERIMENTAL_DERIVATION=true", "-define:KVIST_EXPERIMENTAL_BUILD_CALL=true")


def load_verifier(name):
    path = ROOT / "experiments/static-extensions" / name / "verify.py"
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def check(args, work):
    home = work / "home"
    home.mkdir()
    env = dict(PATH=os.environ["PATH"], HOME=str(home), TMPDIR=str(work) + os.sep,
               KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    compiler = args.compiler or work / "kvist"
    suffix = "-typed" if args.typed else ""
    flags = ("-define:KVIST_EXPERIMENTAL_TYPED_MACROS=true",) if args.typed else FLAGS
    if not args.compiler:
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", *flags, "-out:" + str(compiler)],
                       cwd=ROOT, env=env, check=True, timeout=180)

    def run(folder, command, path, *flags, fresh=False):
        p = subprocess.run([compiler, command, path, *flags], cwd=folder, timeout=180,
                           env=dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env,
                           capture_output=True, text=True)
        if p.returncode:
            raise RuntimeError((p.stdout + p.stderr)[-1800:])
        return p

    def tracked(folder, path, status="miss"):
        p = run(folder, "test", path, "--track-memory", "--ownership-audit", "--explain-cache")
        log = p.stdout + p.stderr
        if f"cache: {status}:" not in log:
            raise RuntimeError(log[:250])
        if "Finished 2 tests" not in log or "Memory tracking is enabled" not in log:
            raise RuntimeError(log[-1200:])
        if any("warning[KVO" in line and path in line for line in log.splitlines()):
            raise RuntimeError("New ownership warning in " + path)
        print(f"{path} passed both tracked tests ({log.count('warning[KVO')} upstream warnings).")

    if args.typed and args.app in (None, "vev"):
        verifier = load_verifier("applications")
        folder = verifier.snapshot(args.repos, work, "vev")
        path = "src/vev_tests/typed.kvist"
        shutil.copytree(ROOT / "experiments/typed-macros/json", folder / "src/json")
        shutil.copyfile(HERE / "vev-typed.kvist", folder / path)
        tracked(folder, path)
        verifier.check_transaction_expansions(compiler, folder / path, work, env, typed=True)
        print("Vev transaction expansions and invalid operation and attribute checks passed.")

    if args.app in (None, "kimen"):
        folder = load_verifier("applications").snapshot(args.repos, work, "kimen")
        path = "src/derived_test.kvist"
        shutil.copyfile(HERE / f"kimen{suffix}.kvist", folder / path)
        tracked(folder, path)
        for value, result in [('topic/Ås', 'true'), ('  ', 'false'), ('a\\nb', 'false')]:
            head = "setting" if args.typed else "derive setting SyncState"
            request = f'({head} valid? "{value}")'
            expansion = run(folder, "macroexpand", path, request).stdout.strip()
            if expansion != f"(defn valid? [] -> bool {result})":
                raise RuntimeError(expansion)

    if args.app in (None, "ro"):
        folder = work / "ro"
        folder.mkdir()
        load_verifier("ro").snapshot(args.repos / "ro/ro-agent-ops", args.repos / "temporal-sdk-odin", folder)
        path = "tests/policy.kvist"
        shutil.copyfile(HERE / f"ro{suffix}.kvist", folder / path)
        helper = folder / "src/company.kvist"
        original = helper.read_text()
        stamp = helper.stat()

        def verify_tag(tag, status):
            tracked(folder, path, status)
            head = "specialize" if args.typed else "derive specialize c.Record"
            request = f'({head} selected? "  ÅPEN  " "in-progress" "add_tags")'
            expected = ('(defn selected? [tag: string phase: string key: string] -> bool '
                        f'(and (= tag "{tag}") (= phase "active") (= key "tags")))')
            expansion = run(folder, "macroexpand", path, request).stdout.strip()
            if expansion != expected:
                raise RuntimeError(expansion)
            warm = run(folder, "compile", path)
            if warm.stdout != run(folder, "compile", path, fresh=True).stdout:
                raise RuntimeError("Generated Odin differs from a fresh compilation")
            return warm.stdout

        def edit(text):
            helper.write_text(text)
            os.utime(helper, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

        initial = verify_tag("åpen", "miss")
        edit(original.replace("(strings.to_lower (strings.trim_space value))",
                              "(strings.to_upper (strings.trim_space value))", 1))
        if initial == verify_tag("ÅPEN", "miss"):
            raise RuntimeError("The edited procedure did not invalidate the derived code")
        edit(original)
        if initial != verify_tag("åpen", "hit"):
            raise RuntimeError("Restoring the source changed the generated code")
        print("Changing case conversion with the same file size and mtime refreshed the generated predicate.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repos", type=Path, required=True)
    parser.add_argument("--app", choices=["ro", "kimen", "vev"])
    parser.add_argument("--typed", action="store_true", help="Use typed macros and ordinary calls")
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    args = parser.parse_args()
    if args.app == "vev" and not args.typed:
        parser.error("the Vev snapshot in this verifier uses --typed")
    with tempfile.TemporaryDirectory(prefix="kvist-policies-") as temp:
        check(args, Path(temp).resolve())
