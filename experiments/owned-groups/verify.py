"""Check nested cleanup across a package boundary, including warm edits."""
import argparse
import csv
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def verify(work, compiler):
    env = dict(os.environ, KVIST_ROOT=str(ROOT / "src/kvist"),
               KVIST_CACHE_DIR=str(work / "cache"), TMPDIR=str(work) + os.sep)
    env.pop("KVIST_NO_COMPILE_CACHE", None)

    def run(*args, cold=False):
        result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=180,
                                env=dict(env, KVIST_NO_COMPILE_CACHE="1") if cold else env)
        if result.returncode:
            raise RuntimeError(f"{args[0]} exited with {result.returncode}\n{result.stdout}{result.stderr}")
        return result.stdout.strip()

    if not compiler:
        compiler = work / "kvist"
        run("odin", "build", "src/cli/kvist", "-warnings-as-errors",
            "-define:KVIST_EXPERIMENTAL_EXTENSIONS=true", "-out:" + str(compiler))
    run(compiler, "test", HERE / "main.kvist", "--track-memory", "--ownership-audit",
        "--generated", work / "groups.odin")
    run("odin", "test", work / "groups.odin", "-file", "-o:speed", "-warnings-as-errors",
        "-no-threaded-checker", "-thread-count:1", "-define:ODIN_TEST_THREADS=1",
        "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        "-out:" + str(work / "groups-test"))

    # The producer and its wrapper can independently change which
    # destructor the unchanged consumer must call.
    for folder in ("producer", "wrapper", "consumer", "app"):
        (work / folder).mkdir()
    producer = work / "producer/producer.kvist"
    producer.write_text("""(package producer)
(defn release-a [xs: (dynamic (dynamic int))] (delete xs) (println "A"))
(defn release-b [xs: (dynamic (dynamic int))] (delete xs) (println "B"))
(defn make-a [] -> (dynamic (dynamic int))
  (experimental-result-cleanup release-a)
  (make (dynamic (dynamic int))))
(defn make-b [] -> (dynamic (dynamic int))
  (experimental-result-cleanup release-b)
  (make (dynamic (dynamic int))))
""")
    wrapper = work / "wrapper/wrapper.kvist"
    wrapper.write_text("""(package wrapper)
(import p "../producer")
(defn rows [] -> (dynamic (dynamic int)) (p.make-a))
""")
    consumer = work / "consumer/consumer.kvist"
    consumer.write_text("""(package consumer)
(import w "../wrapper")
(defn count-groups [] -> int (let [xs (w.rows)] (len xs)))
""")
    app = work / "app/main.kvist"
    app.write_text("""(package main)
(import c "../consumer")
(defn main [] (println (c.count-groups)))
""")
    output = work / "app.odin"

    def check(expected):
        info = run(compiler, "lifetimes", wrapper)
        name = "release_" + expected.lower()
        if ("result cleanup:" not in info or name not in info
                or "producer.kvist:" not in info):
            raise RuntimeError(f"lifetime inspection missed {name} in the producer\n{info}")
        for cold in (False, False, True):
            run(compiler, "compile", app, "--packages", "-o", output, cold=cold)
            report = run(compiler, "lifetimes", consumer, "--calls", cold=cold)
            calls = [r for r in csv.DictReader(report.splitlines(), delimiter="\t") if r["call"] == "w.rows"]
            rows = {r["kind"]: r for r in calls}
            assert rows["direct"]["declaration"] == "rows", calls
            assert Path(rows["direct"]["target_file"]).resolve() == wrapper.resolve()
            assert rows["cleanup"]["declaration"] == "release-" + expected.lower(), calls
            assert Path(rows["cleanup"]["target_file"]).resolve() == producer.resolve()
            assert rows["direct"]["column"] == rows["cleanup"]["column"]
            actual = run("odin", "run", output, "-file", "-warnings-as-errors")
            if actual != expected + "\n0":
                raise RuntimeError(f"expected cleanup {expected}, got {actual!r} (cold={cold})")

    def edit(path, old, new):
        stamp = path.stat()
        text = path.read_text()
        assert text.count(old) == 1 and len(old) == len(new)
        path.write_text(text.replace(old, new))
        os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    check("A")
    edit(producer, "cleanup release-a", "cleanup release-b")
    check("B")
    edit(producer, "make-a [] -> (dynamic (dynamic int))\n  (experimental-result-cleanup release-b",
         "make-a [] -> (dynamic (dynamic int))\n  (experimental-result-cleanup release-a")
    check("A")
    edit(wrapper, "p.make-a", "p.make-b")
    check("B")
    print("Nested producer, wrapper and cached consumer agree on cleanup.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=lambda path: Path(path).resolve())
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kvist-groups-") as temp:
        verify(Path(temp).resolve(), args.compiler)
