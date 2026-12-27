"""Exercise transitive compile-time dependencies through the public Kvist CLI."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, cli, typed=False):
    def encoder(name):
        if typed:
            return f"(codec.encoder {name} Account)"
        return f"(derive codec.encoder Account {name})"

    operation = "compile-time call" if typed else "build-call"

    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if cli is None:
        cli = work / ("kvist.exe" if os.name == "nt" else "kvist")
        flags = ["TYPED_MACROS"] if typed else ["DERIVATION", "BUILD_CALL"]
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(cli),
                        *(f"-define:KVIST_EXPERIMENTAL_{flag}=true" for flag in flags)],
                       cwd=ROOT, env=env, check=True, timeout=180)
    encoder_src = HERE / ("codec-typed/encoder.kvist" if typed else "codec/derive.kvist")
    generator = work / "codec" / encoder_src.name
    generator.parent.mkdir()
    shutil.copyfile(encoder_src, generator)
    codec = work / "codec/codec.kvist"
    shutil.copyfile(HERE / "codec/codec.kvist", codec)
    for folder in ("tests", "policy", "wire"):
        shutil.copytree(HERE / folder, work / folder)
    src = work / "tests/main.kvist"
    if typed:
        original = src.read_text(encoding="utf-8")
        src.write_text(original.replace("(derive codec.encoder Account encode)", encoder("encode")),
                       encoding="utf-8")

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
        form = run("macroexpand", encoder("generated")).stdout.strip()
        expected = (f"(defn generated [row: Account] -> Data {{:{key} row.account-id "
                    ":name row.display-name :is-active row.active? :score row.score})")
        if form != expected:
            raise RuntimeError(f"Unexpected encoder\n{form}")
        if typed:
            value = run("macroexpand", '(comptime (codec.wire-key "account-id"))').stdout.strip()
            if value != f'"{key}"':
                raise RuntimeError(f"Unexpected comptime key {value!r}")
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
    run("frontend-check", errors=(f"{operation} requires a pure scalar", "println"))
    leaf.write_text(branch % "(wire-key field)", encoding="utf-8")
    run("frontend-check", errors=(f"cyclic {operation}", "codec.policy.wire.wire-key -> "
                                  "codec.policy.wire.fallback -> codec.policy.wire.wire-key"))

    # The only definitions of canonical are in referring packages.
    leaf.write_text(branch % "(canonical field)", encoding="utf-8")
    run("frontend-check", errors=(operation, "canonical"))
    leaf.write_bytes(original)
    macro = generator.read_text(encoding="utf-8")
    generator.write_text(macro.replace("wire-key key)", "caller-only key)"), encoding="utf-8")
    run("frontend-check", errors=(operation, "caller-only"))
    generator.write_text(macro, encoding="utf-8")
    library = codec.read_text(encoding="utf-8")
    call = "(policy.wire-key (canonical field))"
    codec.write_text(library.replace(call, "(codec__policy__canonical field)"), encoding="utf-8")
    run("frontend-check", errors=(operation, "codec.policy.canonical"))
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
    parser.add_argument("--typed", action="store_true", help="Use only the typed macro experiment")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-build-deps-") as tmp:
        verify(Path(tmp).resolve(), args.compiler, args.typed)
