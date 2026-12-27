"""Check string generators against the same runtime helpers on the selected Odin."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, compiler, typed):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if compiler is None:
        compiler = work / ("kvist.exe" if os.name == "nt" else "kvist")
        flags = ["TYPED_MACROS"] if typed else ["DERIVATION", "BUILD_CALL"]
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(compiler),
                        *(f"-define:KVIST_EXPERIMENTAL_{flag}=true" for flag in flags)],
                       cwd=ROOT, env=env, check=True, timeout=180)

    src = work / "main.kvist"
    labels = HERE / ("typed/labels.kvist" if typed else "derive.kvist")
    shutil.copyfile(HERE / src.name, src)
    shutil.copyfile(labels, work / labels.name)

    def run(action, *args, errors=()):
        p = subprocess.run([compiler, action, src, *args], cwd=work, env=env,
                           capture_output=True, text=True, timeout=180)
        if errors:
            if p.returncode <= 0 or not all(msg in p.stderr for msg in errors):
                raise RuntimeError(f"Expected {errors!r} from {action}, got {p.returncode}\n{p.stderr}")
        elif p.returncode or "warning[KVO" in p.stderr:
            raise RuntimeError(p.stdout + p.stderr)
        return p

    def check(cache):
        tests = run("test", "--track-memory", "--ownership-audit", "--explain-cache")
        log = tests.stdout + tests.stderr
        for marker in (f"cache: {cache}:", "Memory tracking is enabled", "Finished 5 tests"):
            if marker not in log:
                raise RuntimeError(f"Missing {marker!r}\n{log}")

    check("miss")
    # Inspect literal spelling too. The first byte alone is invalid UTF-8.
    for name, args, scalar, result, expected in (
        ("width", '"api-øfåfø!" "f"', '(span-width (topic "api-øfåfø!") "f")', "int", "4"),
        ("initial", '"Ås"', '(initial-byte "Ås")', "string", r'"\xc3"'),
        ("label", r'"api-\x00a\n!"', r'(topic "api-\x00a\n!")', "string", r'"\x00a\n"'),
        ("normalized-label", '" ÅPEN  "', '(normalized " ÅPEN  ")', "string", '"åpen"'),
    ):
        call = name if typed else f"derive {name} Event"
        form = run("macroexpand", f'({call} chosen {args})').stdout.strip()
        if form != f"(defn chosen [] -> {result} {expected})":
            raise RuntimeError(form)
        if typed:
            value = run("macroexpand", f"(comptime {scalar})").stdout.strip()
            if value != expected:
                raise RuntimeError(f"{scalar} expanded to {value!r}, expected {expected!r}")

    # The first UTF-8 byte is legal on its own. A four-byte slice exceeds "Ås".
    original = src.read_bytes()
    stamp = src.stat()
    src.write_bytes(original.replace(b"(slice key 0 1)", b"(slice key 0 4)"))
    os.utime(src, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
    run("frontend-check", errors=(labels.name + ":", 'first-byte "Ås"', "string slice out of bounds in initial-byte",
                                  "main.kvist:", "note: string operation evaluated here", "(slice key 0 4)"))
    src.write_bytes(original)
    check("hit")
    print("Five string tests, nested expansion, mapped slice error and cache recovery passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    parser.add_argument("--typed", action="store_true", help="Use only the typed macro experiment")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-strings-") as temp:
        verify(Path(temp).resolve(), args.compiler, args.typed)
