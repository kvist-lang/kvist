"""Exercise an imported codec and its diagnostics without changing the source tree."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def verify(work, cli, typed):
    # Share the assertions verbatim. Only the generator requests in the
    # two fixtures differ. Option maps can contain arbitrary caller names.
    def request(source):
        if not typed:
            return source
        return re.sub(r"\(derive codec\.([\w-]+) ([\w.-]+) ([\w-]+)",
                      r"(codec.def\1 \3 \2", source)

    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)
    if cli is None:
        cli = work / ("kvist.exe" if os.name == "nt" else "kvist")
        flags = (["TYPED_MACROS"] if typed else ["DERIVATION", "BUILD_CALL"])
        subprocess.run(["odin", "build", ROOT / "src/cli/kvist", "-out:" + str(cli),
                        *(f"-define:KVIST_EXPERIMENTAL_{flag}=true" for flag in flags)],
                       cwd=ROOT, env=env, check=True, timeout=180)

    def run(*args, fail=False):
        result = subprocess.run([cli, *args], cwd=work, env=env, capture_output=True,
                                text=True, timeout=180)
        log = result.stdout + result.stderr
        if (result.returncode != 0) != fail or "warning[KVO" in log:
            raise RuntimeError(f"Unexpected result for {args}\n{log}")
        return log

    shutil.copytree(HERE / ("typed" if typed else "codec"), work / "codec")
    shutil.copytree(HERE / "support", work / "support")
    for fixture in ("location/location.kvist", "tests/main.kvist"):
        target = work / fixture
        target.parent.mkdir()
        target.write_text(request((HERE / fixture).read_text(encoding="utf-8")), encoding="utf-8")
    tests = work / "tests/main.kvist"

    def check(status):
        log = run("test", tests, "--track-memory", "--ownership-audit", "--explain-cache")
        for expected in ("Memory tracking is enabled", "Finished 9 tests", "cache: " + status):
            if expected not in log:
                raise RuntimeError(f"Missing {expected!r}\n{log}")

    if typed:
        log = run("test", HERE / "typed-tests/main.kvist", "--track-memory", "--ownership-audit")
        if "Finished 2 tests" not in log:
            raise RuntimeError(log)
        print("Generated and handwritten encoders and strict readers agree.")

    check("miss")
    check("hit")
    source = tests.read_text(encoding="utf-8")
    # Both the generator and a caller-provided procedure cross package
    # boundaries. Rename the aliases only in the caller.
    aliased = (source.replace("import data ", "import d ").replace("data.", "d.")
               .replace("import loc ", "import geo ").replace("loc.", "geo."))
    tests.write_text(aliased, encoding="utf-8")
    check("miss")
    check("hit")
    location = work / "location/location.kvist"
    location.write_text(location.read_text(encoding="utf-8").replace("place", "entry"),
                        encoding="utf-8")
    check("miss")
    print("Nine tracked tests passed cold, warm, after alias changes and after a child edit.")

    expansion = run("macroexpand", tests,
                    request("(derive codec.encoder Contact show {:office geo.write :role row :home geo.summary})"))
    for expected in (":address (geo.summary ", ":office (geo.write ", ":role (row "):
        if expected not in expansion:
            raise RuntimeError(f"Missing direct call {expected!r}\n{expansion}")
    native = run("macroexpand", tests, request("(derive codec.decoder Address read-native)"))
    if "(decode-data-strict Address message)" not in native or "convert-keys" in native:
        raise RuntimeError(f"Expected strict decoding without translation\n{native}")

    for options, expected in (
        ("{:home geo.write :office geo.write}", "missing child encoder for :role"),
        ("{}", "missing child encoder for :role"),
        ("{:address geo.write}", "unknown child field :address"),
        ("{:home geo.write :home geo.summary}", "duplicate child encoder for :home"),
        ('{:home "geo.write"}', "expected a native field keyword and an encoder symbol"),
        ("{:home}", "expected a native field keyword and an encoder symbol"),
        ("[geo.write]", "expected one map of child encoders"),
        ("{} {}", "expected one map of child encoders"),
    ):
        log = run("macroexpand", tests, request(f"(derive codec.encoder Contact show {options})"), fail=True)
        if expected not in log or ("missing child" in expected and "note: field declared here" not in log):
            raise RuntimeError(f"Missing diagnostic for {options}\n{log}")
    # A symbol can be syntactically valid yet take the wrong record type.
    tests.write_text(aliased + request("\n(derive codec.encoder Contact broken "
                     "{:home row :office geo.write :role row})\n"), encoding="utf-8")
    log = run("test", tests, fail=True)
    if not all(name in log for name in ("main.kvist:", "Place", "Access", ".home")):
        raise RuntimeError(f"Expected a typed argument error at the generator request\n{log}")
    print("Verified direct calls, native decoding and nine invalid encoder requests.")

    # A name introduced by the key policy collides with a distant native
    # field. The note should point into the model, not the generator.
    model = work / "model"
    model.mkdir()
    (model / "model.kvist").write_text(
        "(package model)\n(defstruct Clash [\n  user-id: i64\n  name: string\n  id: int\n])\n",
        encoding="utf-8")
    caller = work / "main.kvist"
    for generator in ("encoder", "decoder"):
        caller.write_text(
            '(package main)\n(import data "kvist:data")\n(import codec "codec")\n'
            '(import m "model")\n'
            + request(f'(derive codec.{generator} m.Clash convert)\n'),
            encoding="utf-8")
        log = run("frontend-check", caller, fail=True)
        for expected in ("main.kvist:5:1:", "duplicate external key :id",
                         "model.kvist:3:3: note: field declared here"):
            if expected not in log:
                raise RuntimeError(f"Missing {expected!r}\n{log}")
    print("Both generators rejected the alias collision and identified its source field.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda p: Path(p).resolve())
    parser.add_argument("--typed", action="store_true", help="Use only the typed macro experiment")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-records-") as temp:
        verify(Path(temp).resolve(), args.compiler, args.typed)
