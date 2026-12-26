"""Exercise transitive build-call dependencies through the public Kvist CLI."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, cli):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if cli is None:
        cli = work / ("kvist.exe" if os.name == "nt" else "kvist")
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist",
                        "-define:KVIST_EXPERIMENTAL_DERIVATION=true",
                        "-define:KVIST_EXPERIMENTAL_BUILD_CALL=true", "-out:" + str(cli)],
                       cwd=ROOT, env=env, check=True, timeout=180)
    for folder in ("tests", "codec", "policy", "wire"):
        shutil.copytree(HERE / folder, work / folder)
    src = work / "tests/main.kvist"

    def run(action, *args, fresh=False, errors=()):
        options = dict(env, KVIST_NO_COMPILE_CACHE="1") if fresh else env
        p = subprocess.run([cli, action, src, *args], cwd=work, env=options,
                           capture_output=True, text=True, timeout=180)
        log = p.stdout + p.stderr
        if errors:
            if p.returncode <= 0 or not all(msg in p.stderr for msg in errors):
                raise RuntimeError(f"Expected {errors!r} from {action}, got {p.returncode}\n{log}")
        elif p.returncode or "warning[KVO" in log:
            raise RuntimeError(f"{action} failed\n{log}")
        return p

    def graph(fresh):
        out = work / ("fresh" if fresh else "warm")
        if out.exists():
            shutil.rmtree(out)
        out.mkdir()
        run("compile", "--packages", "--ownership-audit", "-o", out / "main.odin",
            "--map", out / "main.map", fresh=fresh)
        files = {p.relative_to(out): p.read_bytes() for p in out.rglob("*") if p.is_file()}
        packages = [p.parent.name for p in files if p.name == "package.odin"]
        if not packages or Path("main.map") not in files or any(
                Path("main.map.packages", name + ".map") not in files for name in packages):
            raise RuntimeError("Missing generated package or source map")
        return files

    def compare(key, status):
        executed = work / "executed"
        if executed.exists():
            shutil.rmtree(executed)
        executed.mkdir()
        tests = run("test", "--track-memory", "--ownership-audit", "--explain-cache",
                    "--generated", executed / "main.odin")
        log = tests.stdout + tests.stderr
        for marker in (f"cache: {status}:", "Memory tracking is enabled", "Finished 2 tests"):
            if marker not in log:
                raise RuntimeError(f"Missing {marker!r}\n{log}")
        form = run("macroexpand", "(derive codec.encoder Account generated)").stdout.strip()
        expected = (f"(defn generated [row: Account] -> Data {{:{key} row.account-id "
                    ":name row.display-name :is-active row.active? :score row.score})")
        if form != expected:
            raise RuntimeError(f"Unexpected encoder\n{form}")
        warm = graph(False)
        if warm != graph(True):
            raise RuntimeError("Cached package graph or source maps differ from a fresh build")
        for path, code in warm.items():
            if path.suffix == ".odin" and (executed / path).read_bytes() != code:
                raise RuntimeError(f"Test ran different generated code at {path}")
        return warm

    def check(key):
        first = compare(key, "miss")
        if first != compare(key, "hit"):
            raise RuntimeError("The second build changed generated code or maps")
        return first

    leaf = work / "wire/wire.kvist"
    original = leaf.read_bytes()
    stamp = leaf.stat()
    baseline = check("id")
    leaf.write_bytes(original.replace(b'"id"', b'"pk"'))
    os.utime(leaf, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
    edited = leaf.stat()
    if (edited.st_size, edited.st_mtime_ns) != (stamp.st_size, stamp.st_mtime_ns):
        raise RuntimeError("Expected the edit to preserve size and modification time")
    if check("pk")[Path("main.odin")] == baseline[Path("main.odin")]:
        raise RuntimeError("The transitive edit did not change the generated caller")
    print("Runtime and generated keys agree across a transitive edit. Cached and fresh graphs match.")

    # No input selects this branch. The planner must still inspect the callee.
    branch = '''(package wire)
(defn wire-key [field: string] -> string
  (if (= field "never") (fallback field) field))
(defn- fallback [field: string] -> string %s)
'''
    leaf.write_text(branch % "(println field)", encoding="utf-8")
    run("frontend-check", errors=("build-call requires a pure string", "println"))
    leaf.write_text(branch % "(wire-key field)", encoding="utf-8")
    run("frontend-check", errors=("cyclic build-call", "codec.policy.wire.wire-key -> "
                                  "codec.policy.wire.fallback -> codec.policy.wire.wire-key"))

    # The only definitions of canonical are in referring packages.
    leaf.write_text(branch % "(canonical field)", encoding="utf-8")
    run("frontend-check", errors=("build-call", "canonical"))
    leaf.write_bytes(original)
    codec = work / "codec/codec.kvist"
    library = codec.read_text(encoding="utf-8")
    codec.write_text(library.replace("(build-call wire-key key)", "(build-call caller-only key)"),
                     encoding="utf-8")
    run("frontend-check", errors=("build-call", "caller-only"))
    call = "(policy.wire-key (canonical field))"
    codec.write_text(library.replace(call, "(codec__policy__canonical field)"), encoding="utf-8")
    run("frontend-check", errors=("build-call", "codec.policy.canonical"))
    private = library.replace(call, "(policy.canonical field)")
    codec.write_text(private, encoding="utf-8")
    line = private.splitlines().index("  (policy.canonical field))") + 1
    run("frontend-check", errors=(f"codec.kvist:{line}:4:", "private or undefined: policy.canonical"))
    codec.write_text(library, encoding="utf-8")
    if compare("id", "hit") != baseline:
        raise RuntimeError("Restoring the helper graph did not recover the original output")
    print("Unselected effects, cycles and package leaks rejected. Original build recovered.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve(), help="prebuilt experimental CLI")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-build-deps-") as tmp:
        verify(Path(tmp).resolve(), args.compiler)
