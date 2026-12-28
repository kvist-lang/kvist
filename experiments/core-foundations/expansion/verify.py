"""Verify that a cached caller follows changes in a slice producer's lifetime."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]

COPY = """(defn copy-input [bytes: []byte] -> []byte
  (let [out (make []byte (len bytes))]
    (copy out bytes)
    out))"""
VIEW = "(defn copy-input [bytes: []byte] -> []byte bytes)"
TEST = """(package tests)
(import t "kvist:test")
(import "../sequences" :refer [mapcat])
(import fun "../functions")
(import input "../input")
(t.deftest bytes
  (let [a ([]byte [1 2])
        b ([]byte [3])
        parts ([][]byte [a nil b])
        all (mapcat input.copy-input parts)
        step (mapcat input.copy-input)
        first (into [dynamic]byte (comp step (take 1)) parts)]
    (t.is (= (len all) 3))
    (t.is (= (len first) 1))
    (t.is (= first[0] 1))
    (set! a[0] 9)
    (t.is (= all[0] 1))
    (t.is (= all[2] 3))))
"""


def verify(work, compiler, app):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"), KVIST_CACHE_DIR=str(work / "cache"))
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*command, cold=False, error=None):
        result = subprocess.run(command, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if error:
            if not result.returncode or error not in result.stdout:
                raise RuntimeError(f"expected {error!r}, got {result.stdout}")
        elif result.returncode:
            raise RuntimeError(result.stdout)

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", ROOT / "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    trial = work / "core-foundations"
    for package in ("sequences", "functions"):
        shutil.copytree(HERE.parent / package, trial / package)
    shutil.copytree(HERE.parents[1] / "core-expansion/collect", work / "core-expansion/collect")
    for name in ("input", "tests"):
        (trial / name).mkdir()
    fresh = COPY
    if app:
        source = (app / "src/client_policy/main.kvist").read_text()
        match = re.search(r"^\(defn copy-input .*?(?=^\(defn |\Z)", source, re.M | re.S)
        if not match:
            raise RuntimeError("expected a copy-input function in the client policy")
        fresh = match.group().rstrip()
    producer = trial / "input/input.kvist"
    client = trial / "tests/main.kvist"
    client.write_text(TEST)
    body = "(package input)\n" + fresh + "\n"
    producer.write_text(body)
    stat = producer.stat()
    output = work / "out.odin"
    for owned in (True, False, True):
        producer.write_text(body if owned else body.replace(fresh, VIEW.ljust(len(fresh))))
        assert producer.stat().st_size == stat.st_size
        os.utime(producer, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        for cold in (False, True):
            run(compiler, "test", client, "--ownership-audit", "--track-memory", "--generated", output, cold=cold)
            code = output.read_text()
            assert code.count("defer delete(kvist_xform_") == (2 if owned else 0), (owned, cold)
    print("Fresh, borrowed and restored callbacks passed both arities on cached and cold builds.")

    # An ordinary native slice returned to the caller retains its explicit owner.
    client.write_text(TEST + """
(t.deftest forward-one-owner
  (let [xs (fun.identity (input.copy-input ([]byte [1 2 3]))) :defer]
    (t.is (= xs[2] 3))))
""")
    run(compiler, "test", client, "--track-memory", "--ownership-audit")
    producer.write_text("""(package input)
(defn copy-input [bytes: []byte] -> []byte
  (if (= (len bytes) 0) bytes (make []byte 2)))
""")
    run(compiler, "compile", client, "-o", output, error="mapcat cannot clean up")
    print("Explicit ownership through identity passed. A mixed slice producer was rejected.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path)
    parser.add_argument("--ro-agent-ops", type=Path, help="read copy-input from a local checkout")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        verify(Path(folder), args.compiler.resolve() if args.compiler else None, args.ro_agent_ops)
