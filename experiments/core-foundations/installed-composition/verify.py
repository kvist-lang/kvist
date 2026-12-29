"""Compare explicit functions with the installed composition trial."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, standard, extensions):
    library = work / "library"
    shutil.copytree(ROOT / "src/kvist", library)
    shutil.copytree(HERE.parent / "functions", library / "functions")
    env = dict(os.environ, KVIST_ROOT=str(library), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False):
        result = subprocess.run(args, cwd=work, text=True, capture_output=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if result.returncode:
            raise RuntimeError(f"{args}\n{result.stdout}\n{result.stderr[-2000:]}")
        return result.stdout.strip()

    if not standard:
        standard = work / "standard"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors", "-out:" + str(standard))
    if not extensions:
        extensions = work / "extensions"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(extensions))

    app = work / "main.kvist"
    generated = work / "main.odin"

    def expect(cli, expected, cold=False):
        for flags in ([], ["--packages"]):
            run(cli, "compile", app, *flags, "--ownership-audit", "-o", generated, cold=cold)
            actual = run("odin", "run", generated, "-file", "-warnings-as-errors")
            if actual != expected:
                raise AssertionError((flags, expected, actual))

    source = (HERE / "main.kvist").read_text()
    app.write_text(source)
    expect(standard, "6 8 true 18")
    print("Typed procedures, eager map and the saved transform agree in standard builds.")

    # Use the same application with only the three definitions replaced.
    before, rest = source.split("(defn score ", 1)
    after = "(def saved " + rest.split("(def saved ", 1)[1]
    rules = """(def score (fun.comp twice add))
(def inside? (fun.every-pred positive? small?))
(def outside? (fun.complement inside?))

"""
    imported = '(import fun "kvist:functions")'
    prefix = before.replace("(package main)", "(package main)\n" + imported)
    app.write_text(prefix + rules + after)
    expect(extensions, "6 8 true 18")
    location = run(extensions, "lookup", app, "fun.comp")
    if str(library / "functions/functions.kvist") not in location:
        raise AssertionError(location)

    referred = prefix.replace(imported, '(import "kvist:functions" :refer [comp every-pred complement])')
    app.write_text(referred + rules.replace("fun.", "") + after)
    expect(extensions, "6 8 true 18")
    print("Qualified and referred macros resolve in the staged library alongside transform comp.")

    # Only an operand's body changes. Force the same mtime and file size.
    metadata = app.stat()
    original = app.read_text()
    changed = original.replace("(+ n 1)", "(+ n 2)")
    if changed == original:
        raise AssertionError("missing operand")
    for content, expected in ((changed, "8 10 true 24"), (original, "6 8 true 18")):
        app.write_text(content)
        os.utime(app, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
        expect(extensions, expected)
        expect(extensions, expected, cold=True)
    print("Operand edits and restoration agree with uncached flat and package builds.")

    suite = (HERE.parent / "composition/main.kvist").read_text()
    app.write_text(suite.replace('"../functions"', '"kvist:functions"'))
    run(extensions, "test", app, "--ownership-audit", "--track-memory")
    print("Installed rules preserve evaluation order, single evaluation and short-circuiting.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--standard-compiler", type=Path)
    parser.add_argument("--compiler", type=Path, help="CLI built with experimental extensions")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-installed-composition-") as directory:
        verify(Path(directory).resolve(), args.standard_compiler and args.standard_compiler.resolve(),
               args.compiler and args.compiler.resolve())
